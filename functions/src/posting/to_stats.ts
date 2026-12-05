// posting/to_stats.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {onDocumentUpdated, onDocumentDeleted, onDocumentWritten} from "firebase-functions/v2/firestore";
import {HttpsError} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {srvInviteRecruitClosureBlock, srvWithdrawInvitesByBusinessEnd} from "../common/application";
import {srvOccupiesSeatToday} from "../common/attendance";
import {srvAssertToAuthority, requireAuth} from "../common/guard";
import {onCall} from "../common/callable";
import {srvIsTransientError} from "../common/errors";
import {db} from "../common/firebase";
import {CONFIRMED_STATUSES} from "../common/statuses";
import {srvResolveAppWdId} from "../common/to_counters";
import type {SrvSlotWdShape} from "../common/to_counters";
import {
  PENDING_STATUSES,
  srvFlexToFullFromSlots,
  srvSyncToStatusSafely,
  srvTsAtLeast,
  syncGroupMasterStatus,
} from "./shared";

/**
 * [INVITE-TERMINAL] 사업장 쪽 사건으로 초대가 끝났을 때 원장에 남길 사유.
 *
 *   이유를 **아는** 경우만 코드를 준다 — 수동 마감(공고·날짜·업무), 사업장
 *   비활성, 공고 삭제. 사유 없는 CLOSED·INTEGRITY_CHECK 처럼 출처를 모르는
 *   종료는 null(철회하지 않는다): 화면은 종료로 보이고 초대는 기한에 만료된다.
 *
 * @param {Record<string, unknown>} toData 공고(종료 후)
 * @return {string|null} 사유 코드
 */
function srvBusinessSideInviteEndReason(toData: Record<string, unknown>): string | null {
  if (toData["isDeleted"] === true) return "TO_DELETED";
  if (toData["closedReason"] === "BUSINESS_DEACTIVATED") return "BUSINESS_DEACTIVATED";
  if (toData["isManualClosed"] === true || toData["closedBy"] != null) return "RECRUIT_CLOSED";
  return null;
}
export const syncTOStats = onDocumentWritten(
  {document: "applications/{applicationId}", region: "asia-northeast3", retry: true},
  async (event) => {
    const before = event.data?.before?.data();
    const after = event.data?.after?.data();

    const beforeStatus = before?.status as string | undefined;
    const afterStatus = after?.status as string | undefined;

    // [R10] 좌석 표식 변화도 집계를 바꾼다 — status 만 보면 놓친다.
    //
    //   `staffingReleasedAt` 는 status 를 CONFIRMED 그대로 두고 정원만
    //   되돌린다(`callableReleaseNoshowSeat` · `callableBatchCancelNoShow` ·
    //   `callableAcceptConfirmedReassignment`). 그래서 이 가드가 status 만
    //   보던 동안 그 경로에는 canonical 재계산이 **한 번도 돌지 않았다** —
    //   제품 주석도 그 사실을 적어 두고 있었다("syncTOStats가 발동하지
    //   않으므로 FULL→ACTIVE 전환 명시적 처리").
    //
    //   그 경로의 카운터는 delta 하나에만 의존했고, delta 는 fence 시각을
    //   남기지 않는다. 그래서 그 변경 전에 원장을 읽은 절대 쓰기가 나중에
    //   커밋하면 반납이 지워지고, 되돌릴 이벤트가 없어 그대로 남았다
    //   (실측: scripts/r10-emu-contract-b.js R10-4).
    const seatMarkChanged =
      (before?.staffingReleasedAt == null) !== (after?.staffingReleasedAt == null);

    // 상태·좌석 표식 변경이 없으면 카운터 변화 없음 → 불필요한 집계 skip
    if (beforeStatus === afterStatus && !seatMarkChanged) return;

    const toId = (after?.toId ?? before?.toId) as string | undefined;
    const slotId = (after?.slotId ?? before?.slotId) as string | undefined;

    if (!toId) return;

    try {
      await _syncTOCounters(toId, slotId);
    } catch (e) {
      if (srvIsTransientError(e)) throw e; // retry:true 가 다시 실행한다
      console.error(`[syncTOStats] 영구 오류 — 재시도하지 않고 기록 (to=${toId} slot=${slotId ?? "-"}):`, e);
      await db.collection("stats_sync_failures").doc(`${toId}__${slotId ?? "_"}`).set({
        toId, slotId: slotId ?? null,
        applicationId: event.params?.applicationId ?? null,
        error: String((e as Error)?.message ?? e).slice(0, 500),
        // 재집계 경로: 같은 공고 지원서의 다음 상태 변경(이 트리거) 또는 운영자 수동 재집계 — 이 문서를 보고 처리 뒤 지운다.
        recovery: "syncTOStats_next_write_or_manual_recount",
        at: admin.firestore.FieldValue.serverTimestamp(),
      }).catch((we) => { console.error("[syncTOStats] 영구 오류 기록 실패 — 재시도로 넘긴다:", we); throw e; });
    }
  }
);

/**
 * [R9] 공고 합계(`totalPending`/`totalConfirmed`)의 **절대값 쓰기**.
 *
 *   절대 writer 는 원장을 transaction 밖에서 읽고 그 스냅샷을 무조건 썼다.
 *   그래서 **먼저 읽은 쪽이 나중에 커밋**하면 최신값이 낡은 값으로 덮였다.
 *   후속 원장 이벤트가 없으면 그대로 남는다.
 *
 *   실측(scripts/r9-emu-to-order.js, 지원서 4008건 = 스캔 9페이지):
 *     · 재집계가 1페이지를 읽은 뒤(대기 6) 취소가 커밋됐다
 *     · 트리거가 +269ms 에 대기 5 를 커밋했다(statsUpdatedAt 전진)
 *     · 재집계가 +923ms 에 대기 6 을 커밋했다(statsUpdatedAt 그대로)
 *     · 8초간 후속 이벤트 없이 원장 5 / 저장 6 으로 남았다
 *
 *   "TO 문서가 그 사이에 바뀌었는가"로 막으면 안 된다. 그러면 이번에는
 *   **더 최신 원장을 본 쪽이** 거부되어 낡은 값이 남는 경우가 생긴다.
 *   기준은 누가 먼저 썼는지가 아니라 **누가 더 최신 원장을 보았는지**다.
 *
 *   그래서 값과 함께 그 값을 만든 **서버 읽기 시각**(`readTime`)을 적고,
 *   transaction 안에서 저장된 시각과 비교해 더 낡으면 쓰지 않는다.
 *   delta writer(`FieldValue.increment`)는 그대로 둔다 — 원장 변경이 트리거를
 *   깨우고, 그 트리거의 읽기 시각이 더 최신이므로 결국 그 값이 이긴다.
 *
 * @param {FirebaseFirestore.DocumentReference} toRef 공고
 * @param {FirebaseFirestore.Timestamp} sourceReadAt 이 값을 만든 **가장 이른**
 *   원장 읽기 시각. 값의 신선도는 가장 오래된 입력에 의해 정해진다.
 * @param {Record<string, unknown>} totals 쓸 필드들(합계·상태·업무별 카운터)
 * @return {Promise<boolean>} 실제로 썼으면 true, 낡아서 건너뛰면 false
 */
async function srvCommitToTotals(
  toRef: FirebaseFirestore.DocumentReference,
  sourceReadAt: FirebaseFirestore.Timestamp,
  totals: Record<string, unknown>
): Promise<boolean> {
  return db.runTransaction(async (tx) => {
    const cur = await tx.get(toRef);
    if (!cur.exists) return false;
    const prev = cur.get("statsSourceReadAt") as
      FirebaseFirestore.Timestamp | undefined;
    if (prev && srvTsAtLeast(prev, sourceReadAt)) {
      console.log(
        `[srvCommitToTotals] 낡은 스냅샷 — 건너뜀: ${toRef.id} ` +
        `내읽기=${sourceReadAt.toDate().toISOString()} ` +
        `저장된읽기=${prev.toDate().toISOString()}`);
      return false;
    }
    tx.update(toRef, {...totals, statsSourceReadAt: sourceReadAt});
    return true;
  });
}

/**
 * [R9] 여러 읽기로 만든 값의 신선도 — **가장 이른** 읽기 시각.
 *
 * @param {Array<FirebaseFirestore.Timestamp | undefined>} times 읽기 시각들
 * @return {FirebaseFirestore.Timestamp} 그중 가장 이른 것
 */
function srvEarliestReadAt(
  times: Array<FirebaseFirestore.Timestamp | undefined>
): FirebaseFirestore.Timestamp {
  let out: FirebaseFirestore.Timestamp | undefined;
  for (const t of times) {
    if (!t) continue;
    if (!out || srvTsAtLeast(out, t)) out = t;
  }
  // 읽기 시각을 못 얻는 구현은 없다. 그래도 값이 없으면 지금으로 둔다 —
  // 그러면 이 쓰기가 최신으로 취급된다(기존 동작과 같다).
  return out ?? admin.firestore.Timestamp.now();
}

/**
 * [R7-6] 절대 재계산의 쓰기 모양.
 *
 *   **슬롯이 가진 모든 wdId 를 먼저 0 으로 깐다.** 지원자가 남지 않은 업무의
 *   키를 건너뛰면 옛 값이 그대로 남는다 — 절대 재계산인데 결과가 절대가 아니다.
 *   (`callableRecalculateTOStats` 가 실제로 그랬다: 취소로 인원이 0 이 되면
 *   그 wdId 는 집계에 나타나지 않아 dot-update 대상에서 빠졌다.)
 *
 *   그리고 `getWorkDetailCount` 는 wdId 는 있는데 카운터 항목이 없으면
 *   fail-closed 로 막는다. 0 으로라도 깔아 두는 것이 그 계약과도 맞다.
 *
 *   [failClosed] 면 빈 객체를 돌려준다 — 그 슬롯의 업무 카운터는 손대지 않는다.
 */
function srvBuildWdCountsUpdate(
  slotWds: Record<string, unknown>[],
  counts: Record<string, {pending: number; confirmed: number}>,
  failClosed: boolean
): Record<string, number> {
  if (failClosed) return {};
  const out: Record<string, number> = {};
  for (const wd of slotWds) {
    const id = wd["wdId"] as string | undefined;
    if (!id) continue;
    out[`workDetailCounts.${id}.confirmedCount`] = 0;
    out[`workDetailCounts.${id}.pendingCount`] = 0;
  }
  for (const [wdId, c] of Object.entries(counts)) {
    out[`workDetailCounts.${wdId}.confirmedCount`] = c.confirmed;
    out[`workDetailCounts.${wdId}.pendingCount`] = c.pending;
  }
  return out;
}

/**
 * [R7-7] 슬롯 하나의 파생 카운터를 **transaction 안에서 다시 세어** 쓴다.
 *
 *   왜 transaction 인가 — 실측한 결함 때문이다.
 *
 *   절대 재계산은 원장을 transaction 밖에서 읽고 `batch` 로 **무조건** 썼다.
 *   conflict detection 도 precondition 도 없으니, 읽은 뒤 원장이 바뀌면
 *   낡은 값이 최신 값을 덮는다. Emulator 에서 재현했다 — 지원서 482건으로
 *   재집계를 6.9초로 늘린 뒤 그 사이에 한 명을 취소하자, 원장은 대기 1인데
 *   슬롯·업무 카운터가 2 로 남았고 후속 이벤트가 없어 그대로 있었다.
 *
 *   여기서는 **쓰기 시점에** 읽는다. Firestore transaction 은 읽은 결과가
 *   커밋 전에 바뀌면 재시도하므로, 낡은 스냅샷으로 쓰는 일 자체가 없어진다.
 *   범위가 슬롯 하나라 읽기량도 작다.
 *
 * @param {FirebaseFirestore.DocumentReference} toRef 공고 문서
 * @param {string} slotId 슬롯 id
 * @param {(d: FirebaseFirestore.DocumentSnapshot) => boolean} occupiesSeatToday
 *        좌석 점유 판정 — 공고 단위 집계와 같은 규칙을 쓴다
 * @return {Promise<{pending: number; confirmed: number} | null>}
 *         쓴 값. 슬롯이 없으면 null.
 */
async function srvSyncSlotCountersTx(
  toRef: FirebaseFirestore.DocumentReference,
  slotId: string,
  occupiesSeatToday: (d: FirebaseFirestore.DocumentSnapshot) => boolean
): Promise<{pending: number; confirmed: number} | null> {
  const slotRef = toRef.collection("slots").doc(slotId);
  const appsRef = db.collection("applications").where("toId", "==", toRef.id);
  const slotAppsRef = appsRef.where("slotId", "==", slotId);
  const FIELDS = ["status", "wdId", "workDetailId", "startTime", "endTime",
    "selectedWorkType", "staffingReleasedAt", "type",
    "workEndDate", "actualResignDate"] as const;

  return db.runTransaction(async (tx) => {
    const [slotDoc, pendingDocs, seatedDocs] = await Promise.all([
      tx.get(slotRef),
      tx.get(slotAppsRef.where("status", "in", PENDING_STATUSES).select(...FIELDS)),
      tx.get(slotAppsRef.where("status", "in", CONFIRMED_STATUSES).select(...FIELDS)),
    ]);
    if (!slotDoc.exists) return null;

    const rawSlotWds =
      (slotDoc.data()?.workDetails as Record<string, unknown>[] | undefined) ?? [];
    const slotWdInfo: SrvSlotWdShape = {
      wds: rawSlotWds,
      isNewSchema: rawSlotWds.some(
        (wd) => typeof wd["wdId"] === "string" && (wd["wdId"] as string).length > 0),
    };
    const tally: Record<string, {pending: number; confirmed: number}> = {};
    let failClosed = false;
    let confirmed = 0;

    const tallyOne = (
      d: FirebaseFirestore.QueryDocumentSnapshot, isPending: boolean
    ): void => {
      if (!isPending) {
        if (d.get("staffingReleasedAt") != null) return;
        if (!occupiesSeatToday(d)) return;
        confirmed++;
      }
      const r = srvResolveAppWdId({
        wdId: d.get("wdId") as string | undefined,
        workDetailId: d.get("workDetailId") as string | undefined,
        startTime: d.get("startTime") as string | undefined,
        endTime: d.get("endTime") as string | undefined,
        selectedWorkType: d.get("selectedWorkType") as string | undefined,
      }, slotWdInfo);
      if (r.via === "ambiguous" || r.via === "unresolved") { failClosed = true; return; }
      if (!r.wdId) return; // legacy 슬롯 — 업무 단위 축이 없다
      tally[r.wdId] ??= {pending: 0, confirmed: 0};
      if (isPending) tally[r.wdId].pending++;
      else tally[r.wdId].confirmed++;
    };
    for (const d of pendingDocs.docs) tallyOne(d, true);
    for (const d of seatedDocs.docs) tallyOne(d, false);

    if (failClosed) {
      console.warn(
        `[srvSyncSlotCountersTx] 슬롯 ${slotId}: unresolved/ambiguous 지원서 존재 ` +
        "→ workDetailCounts 미갱신 (fail-closed)");
    }
    // [R7-SLOT-STATUS-OWNER] 슬롯의 모집 상태는 **이 트랜잭션**이 정한다.
    //
    //   이전에는 _syncTOCounters가 집계를 끝낸 뒤 별도 트랜잭션에서 status를
    //   썼다. 그 판단의 근거는 트랜잭션 **밖에서** 읽은 스냅샷이었고, TO 합계
    //   쓰기에는 낡은 스냅샷 fence(srvCommitToTotals)가 있었지만 슬롯 status
    //   쓰기에는 없었다. 그래서 트리거가 두 번 겹칠 때:
    //
    //     run A(최신 읽기) → 합계 1, TO FULL, slot full
    //     run B(더 이른 읽기) → 합계는 fence가 막고, **slot status만** open으로 덮음
    //
    //   DEV 실측(TO-I): `TO.status=FULL / slot.status=open / confirmed 1 = 필요 1`.
    //   로그에 `[srvCommitToTotals] 낡은 스냅샷 — 건너뜀`이 남아 있었다.
    //   그 상태로 남으면 날짜 칩이 '모집중'으로 보인다(SlotModel.isFull 경유).
    //
    //   같은 트랜잭션에서 센 confirmed로 같은 순간에 status를 정하면, 카운터와
    //   상태가 서로 다른 시점을 말할 수 없다. 판정식은 기존과 같다 —
    //   callableConfirmApplication·callableReopenSlots와 같은 한 벌이다.
    //   사람이 마감한 슬롯은 건드리지 않는다(기존 가드 유지). 인원 충족은
    //   모집의 끝이지 근무의 끝이 아니므로 closed로 바꾸지 않는다.
    const slotRequired = rawSlotWds.reduce(
      (acc, wd) => acc + ((wd["requiredCount"] as number | undefined) ?? 0), 0);
    const curSlotStatus = slotDoc.get("status") as string | undefined;
    const slotManualClosed = slotDoc.get("isManualClosed") === true;
    const nextSlotStatus = confirmed >= slotRequired ? "full" : "open";
    const slotStatusUpdate =
      (!slotManualClosed && curSlotStatus !== "closed" && slotRequired > 0 &&
        curSlotStatus !== nextSlotStatus) ?
        {status: nextSlotStatus} : {};
    tx.update(slotRef, {
      pendingCount: pendingDocs.size,
      confirmedCount: confirmed,
      ...slotStatusUpdate,
      ...srvBuildWdCountsUpdate(rawSlotWds, tally, failClosed),
    });
    return {pending: pendingDocs.size, confirmed};
  });
}

async function _syncTOCounters(toId: string, slotId?: string): Promise<void> {
  const toRef = db.collection("tos").doc(toId);

  // TO 삭제된 경우 update()가 NOT_FOUND 예외 → 7번 재시도 루프 방지
  const toSnap = await toRef.get();
  if (!toSnap.exists) {
    console.warn(`[syncTOStats] TO 문서 없음 — skip: ${toId}`);
    return;
  }

  const appsRef = db.collection("applications").where("toId", "==", toId);

  // [SYSTEM-INTEGRATION-CROSS-SLICE-1A] 占有 중인 좌석을 센다.
  //
  //   좌석을 반납한 지원서는 status가 CONFIRMED 그대로다(NO_SHOW 이력 보존).
  //   그래서 status만 세면 반납한 자리가 다시 차 있는 것으로 돌아온다.
  //
  //   반납 여부의 canonical 표식은 `staffingReleasedAt`이고, 이 필드는 반납된
  //   문서에만 존재한다. Firestore 집계 쿼리로는 "필드가 있는 문서"를 셀 수
  //   없다 — `== null`은 명시적 null만, `!= null`·`orderBy`는 새 인덱스를
  //   요구한다(실측 확인). 불리언 표식을 따로 두면 그 필드가 없는 **기존**
  //   반납 문서가 자동으로 빠져 다시 좌석으로 세어진다(실측: 기대 1 · 실제 2).
  //
  //   그래서 확정 상태 문서를 직접 읽고 걸러 센다. 읽는 범위는 이 공고의
  //   확정 지원서뿐이고, 필요한 두 필드만 가져온다. 한 번 읽어 공고 단위와
  //   슬롯 단위를 함께 만든다 — 이전의 count() 4번을 대체한다.
  // [R7-P1-2 DEVICE.1C] 기간이 끝난 장기 약속은 좌석을 차지하지 않는다.
  //
  //   좌석 반납(staffingReleasedAt)과 같은 이유다 — status 는 이력이라
  //   그대로 두고, 좌석만 비운다. 다만 종료는 **날짜로** 일어난다.
  //   취소된 것이 아니므로 상태 전이가 없고, 그래서 status 만 세면
  //   9/22 에 끝난 계약이 9/27 의 정원을 영원히 차지한다.
  //
  //   effectiveEnd = actualResignDate ?? workEndDate — 클라이언트
  //   `ApplicationModel.occupiesSeatOn` 및 `srvLongTermEligibleOnDay` 와
  //   같은 식이다. 새 판정 규칙을 만들지 않는다.
  // [R7-7] 판정은 공유 함수 하나다 — 트리거와 재집계가 같은 규칙을 쓴다.
  const occupiesSeatToday = srvOccupiesSeatToday;

  const countCommittedSeats = async (): Promise<{
    to: number;
    bySlot: Map<string, number>;
    byWorkType: Map<string, number>;
    readAt?: FirebaseFirestore.Timestamp;
  }> => {
    const bySlot = new Map<string, number>();
    const byWorkType = new Map<string, number>();
    let to = 0;
    // [R9] 이 값의 신선도는 **첫 페이지**를 읽은 시각이다 — 그 뒤의 변경은
    //   앞 페이지에 반영되지 않는다.
    let readAt: FirebaseFirestore.Timestamp | undefined;
    let cursor: FirebaseFirestore.DocumentSnapshot | undefined;
    for (;;) {
      let q = appsRef
        .where("status", "in", CONFIRMED_STATUSES)
        .select("slotId", "staffingReleasedAt", "selectedWorkType",
          "type", "workEndDate", "actualResignDate")
        .limit(500);
      if (cursor) q = q.startAfter(cursor);
      const page = await q.get();
      if (!readAt) readAt = page.readTime;
      if (page.empty) break;
      for (const d of page.docs) {
        if (d.get("staffingReleasedAt") != null) continue; // 반납된 자리
        if (!occupiesSeatToday(d)) continue; // 기간이 끝난 약속
        to++;
        const sid = d.get("slotId") as string | undefined;
        if (sid) bySlot.set(sid, (bySlot.get(sid) ?? 0) + 1);
        const wt = d.get("selectedWorkType") as string | undefined;
        if (wt) byWorkType.set(wt, (byWorkType.get(wt) ?? 0) + 1);
      }
      if (page.size < 500) break;
      cursor = page.docs[page.size - 1];
    }
    return {to, bySlot, byWorkType, readAt};
  };

  if (!slotId) {
    // contract TO: TO 카운터 + 업무별 확정 카운터 재계산
    // workTypeConfirmedCounts.$workType은 applyToTO 정원 초과 체크에서 직접 읽으므로
    // 앱 increment 실패 시 영구 불일치 방지를 위해 CF가 count()로 교정.
    const toData = toSnap.data();
    const contractWorkDetails =
      (toData?.workDetails as Array<{workType?: string}> | undefined) ?? [];
    const contractWorkTypes = [
      ...new Set(
        contractWorkDetails.map((d) => d.workType).filter((w): w is string => !!w)
      ),
    ];

    // [R7-P1-2 DEVICE.1C] 업무별 카운터도 같은 좌석 정의를 쓴다.
    //
    //   이 값은 확정 가드가 직접 읽는다(`conf >= req` → 정원 초과).
    //   그런데 status 만 세는 `count()` 였다 — 좌석 반납도, 기간 종료도
    //   보지 못했다. DEV 실측: 현재 좌석 0 인 공고가 `사무업무: 1` 을 들고
    //   있어 2명이 필요한 자리에 1명만 확정할 수 있었다.
    //
    //   `countCommittedSeats` 가 이미 확정 문서를 한 번 훑으므로 거기서
    //   업무별로도 센다 — count() 질의 N 개가 함께 사라진다.
    const [seats, pendingSnap] = await Promise.all([
      countCommittedSeats(),
      appsRef.where("status", "in", PENDING_STATUSES).count().get(),
    ]);

    const workTypeConfirmedUpdate: Record<string, number> = {};
    for (const wt of contractWorkTypes) {
      workTypeConfirmedUpdate[`workTypeConfirmedCounts.${wt}`] =
        seats.byWorkType.get(wt) ?? 0;
    }

    const confirmedCnt = seats.to;
    const totalRequired = (toData?.totalRequired as number) ?? 0;
    // [R9] 낡은 스냅샷이 최신을 덮지 않는다 — srvCommitToTotals 참고.
    const applied = await srvCommitToTotals(
      toRef,
      srvEarliestReadAt([seats.readAt, pendingSnap.readTime]),
      {
        totalConfirmed: confirmedCnt,
        totalPending: pendingSnap.data().count,
        statsUpdatedAt: admin.firestore.FieldValue.serverTimestamp(),
        ...workTypeConfirmedUpdate,
      });
    // 건너뛴 경우 status 도 쓰지 않는다 — 같은 낡은 스냅샷에서 나온 판단이다.
    if (applied) await srvSyncToStatusSafely(toRef, totalRequired, confirmedCnt);
    return;
  }

  // flex TO: TO + 슬롯 집계 전체 병렬 실행 후 배치 쓰기
  // [R7-7] 슬롯 범위 카운터는 **transaction 안에서 다시 세어** 쓴다.
  //
  //   6차에는 여기서 문서를 읽어 batch 로 함께 썼다. 그 모양은 읽은 뒤
  //   원장이 바뀌면 낡은 값을 그대로 덮는다 — 실측으로 재현했다.
  //   이제 srvSyncSlotCountersTx 가 쓰기 시점에 다시 센다.
  //   공고 단위 합계는 아래에 남는다(범위가 공고 전체라 비용이 다르다).
  await srvSyncSlotCountersTx(toRef, slotId, occupiesSeatToday);

  // [R7-SLOT-STATUS-OWNER] 슬롯 범위 값(카운터·status)은 위 트랜잭션이 모두 썼다.
  //   여기서 읽는 것은 **공고 단위** 합계뿐이다.
  const [seats, toPendingSnap] = await Promise.all([
    countCommittedSeats(),
    appsRef.where("status", "in", PENDING_STATUSES).count().get(),
  ]);
  // [Phase 8.1E.5] workTypeCountsUpdate 제거 — workTypeCounts 더 이상 재계산하지 않음

  const flexToData = toSnap.data();
  const flexTotalRequired = (flexToData?.totalRequired as number) ?? 0;
  const flexConfirmedCnt = seats.to;
  // [R7-7] 슬롯 문서는 위에서 transaction 으로 이미 썼다.
  //   여기서는 공고 단위 합계만 쓴다 — 슬롯 값을 다시 덮지 않는다.
  // [R9] 낡은 스냅샷이 최신을 덮지 않는다 — srvCommitToTotals 참고.
  const flexApplied = await srvCommitToTotals(
    toRef,
    srvEarliestReadAt([seats.readAt, toPendingSnap.readTime]),
    {
      totalConfirmed: flexConfirmedCnt,
      totalPending: toPendingSnap.data().count,
      statsUpdatedAt: admin.firestore.FieldValue.serverTimestamp(),
    });
  // [CROSS-DOMAIN-R5.3D.1] TO status는 커밋 시점 상태로 판정한다.
  // [R9] 합계를 건너뛰었으면 status 도 쓰지 않는다 — 같은 스냅샷의 판단이다.
  if (flexApplied) {
    // [INVITE-CAPACITY] 슬롯 공고의 FULL 은 슬롯 상태에서 판정한다.
    //   조회에 실패하면 status 를 건드리지 않는다(낡은 합계로 FULL 을 쓰지 않는다).
    let flexFull: boolean | null = null;
    try {
      flexFull = await srvFlexToFullFromSlots(toRef);
    } catch (e) {
      console.warn(`[syncTOStats] 슬롯 상태 조회 실패 — status 미갱신 ${toRef.id}:`, e);
    }
    if (flexFull !== null) {
      await srvSyncToStatusSafely(toRef, flexTotalRequired, flexConfirmedCnt, flexFull);
    }
  }
  // [R7-SLOT-STATUS-OWNER] 슬롯 status는 srvSyncSlotCountersTx가 카운터와 같은
  //   트랜잭션에서 이미 정했다. 여기서 다시 쓰지 않는다 — 이 지점의 판단 근거는
  //   트랜잭션 **밖에서** 읽은 스냅샷이고, 그래서 낡은 트리거 실행이 최신 상태를
  //   open으로 덮었다(TO 합계는 fence가 막는데 이 쓰기만 막히지 않았다).
}

// ═══════════════════════════════════════════════════════════
// 🔗 그룹 마스터 TO 자동 동기화 트리거
// ═══════════════════════════════════════════════════════════

/**
 * [SM-01 수정] 멤버 TO의 status가 바뀔 때 그룹 마스터 TO 상태 자동 동기화.
 *
 * 문제: Flutter batchReopenSlots → _syncTOCascadeStatus가 TO status를 업데이트해도
 *       CF의 syncGroupMasterStatus는 자정 작업에서만 직접 호출되므로
 *       슬롯 재오픈 후 그룹 마스터가 ACTIVE로 복구되지 않는 상태 불일치 발생.
 *
 * 해결: Firestore 트리거로 TO 상태 변경 → 그룹 마스터 자동 동기화.
 *       isGroupMaster === true인 마스터 TO 업데이트는 skip(무한 루프 방지).
 */
export const onTOStatusChanged = onDocumentUpdated(
  {document: "tos/{toId}", region: "asia-northeast3"},
  async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    if (!before || !after) return;

    // [INVITE-TERMINAL] 사업장 쪽 사건(수동 마감·사업장 비활성·삭제)으로 공고의
    //   초대 효력이 **지금** 끝났으면 남은 INVITED 를 철회하고 대기 자리를 돌려준다.
    //   writer(callableCloseTOManually·onBusinessDeactivated·callableDeleteTO)가
    //   무엇이든 같은 자리에서 처리한다. 자동 접수 마감은 종료가 아니므로 오지 않는다.
    try {
      const wasOpen = srvInviteRecruitClosureBlock(before, undefined, undefined) == null;
      const nowEnded = srvInviteRecruitClosureBlock(after, undefined, undefined) != null;
      const reason = srvBusinessSideInviteEndReason(after);
      if (wasOpen && nowEnded && reason) {
        await srvWithdrawInvitesByBusinessEnd({
          toId: event.params.toId, reason,
          actor: (after.closedBy as string | undefined) ?? null,
        });
      }
    } catch (e) {
      console.error(`[onTOStatusChanged] 초대 철회 실패 ${event.params.toId}:`, e);
    }

    // 상태 변경이 없으면 skip — 불필요한 그룹 동기화 방지
    if (before.status === after.status) return;

    // 마스터 TO 자체가 변경된 경우 skip — 무한 루프 방지
    if (after.isGroupMaster === true) return;

    const groupId = after.groupId as string | undefined;
    if (!groupId) return;

    await syncGroupMasterStatus(db, groupId);
  }
);

// ═══════════════════════════════════════════════════════════
// 🗑️ TO 삭제 cascade (H-10 서버 사이드 안전망)
// ═══════════════════════════════════════════════════════════
/**
 * 클라이언트의 deleteTO()가 네트워크 단절 등으로 미완료됐을 때 고아 데이터 방지.
 * 처리 순서: slots → applications → attendance → schedule_change_requests → notifications
 * - wageTransferred / wageConfirmed 상태 attendance는 임금 정산 완료이므로 보존.
 * - 이미 삭제된 문서에 대한 batch.delete()는 Firestore가 no-op 처리 → 멱등 보장.
 */
export const onTODeleted = onDocumentDeleted(
  {
    document: "tos/{toId}",
    region: "asia-northeast3",
    retry: true,
  },
  async (event) => {
    const toId = event.params.toId;
    const snap = event.data;
    if (!snap) return;
    const toData = snap.data();
    const businessId = toData?.businessId as string | undefined;

    console.log(`[onTODeleted] cascade 시작: toId=${toId}, businessId=${businessId}`);

    const PAGE = 499;

    // ── 1. slots 서브컬렉션 삭제 ──
    {
      const slotsRef = db.collection(`tos/${toId}/slots`);
      let last: FirebaseFirestore.DocumentSnapshot | undefined;
      while (true) {
        let q: FirebaseFirestore.Query = slotsRef.limit(PAGE);
        if (last) q = q.startAfter(last);
        const snap2 = await q.get();
        if (snap2.empty) break;
        const batch = db.batch();
        snap2.docs.forEach((d) => batch.delete(d.ref));
        await batch.commit();
        if (snap2.docs.length < PAGE) break;
        last = snap2.docs[snap2.docs.length - 1];
      }
    }

    // ── 2. applications 수집 + 삭제 (페이지네이션) ──
    // [M-4 수정 2026-07-15] 무제한 .get() → while 루프로 교체, CF 타임아웃 방지
    const appIds: string[] = [];
    {
      let lastApp: FirebaseFirestore.DocumentSnapshot | undefined;
      while (true) {
        let q: FirebaseFirestore.Query = db.collection("applications")
          .where("toId", "==", toId).limit(PAGE);
        if (lastApp) q = q.startAfter(lastApp);
        const pageSnap = await q.get();
        if (pageSnap.empty) break;
        const batch = db.batch();
        pageSnap.docs.forEach((d) => { appIds.push(d.id); batch.delete(d.ref); });
        await batch.commit();
        if (pageSnap.docs.length < PAGE) break;
        lastApp = pageSnap.docs[pageSnap.docs.length - 1];
      }
    }

    // ── 3. attendance — 지우지 않는다 ────────────────────────────────────
    //
    // [PREDEVICE-HISTORY-RETENTION] 공고 lifecycle과 근무·급여 기록 lifecycle은
    //   분리한다. 공고가 사라졌다는 사실은 사람이 그 날 일했다는 사실을 바꾸지
    //   않는다.
    //
    //   이전에는 wageStatus가 transferred/confirmed인 것만 남기고 나머지를
    //   지웠다. 그 "나머지"에는
    //     · calculated — 금액이 이미 계산돼 관리자 확정만 남은 급여
    //     · pending    — 근로자가 실제로 출근을 찍어 생긴 근무 기록
    //   이 들어 있었다. attendance 문서는 체크인 또는 NO_SHOW writer로만
    //   생기므로, 사실상 모든 문서가 실제 근무 또는 기록된 결근을 뜻한다.
    //   지울 수 있는 "빈 껍데기"는 없다.
    //
    //   callableDeleteTO는 애초에 soft delete라 이 트리거를 타지 않는다
    //   (isDeleted=true, "법적 기록 보존"). 이 경로는 콘솔에서 tos 문서를
    //   직접 지웠을 때만 도는 안전망인데, 안전망이 돈과 근무 기록을 지우고
    //   있었다. 공고 정리를 이유로 근로기준법상 보존 대상을 잃지 않는다.
    //
    //   attendance는 businessId/userId로 조회되고 toId로 조인하지 않으므로
    //   (callableGetAdminAttendances, getMyMonthlyAttendances 모두 그렇다)
    //   공고가 없어도 관리자·근로자 양쪽에서 그대로 읽힌다.
    if (appIds.length > 0) {
      const attCounts = await Promise.all(
        appIds.slice(0, 30).map((appId) =>
          db.collection("attendance")
            .where("applicationId", "==", appId)
            .count().get()
        )
      );
      const kept = attCounts.reduce((a, c) => a + c.data().count, 0);
      if (kept > 0) {
        console.log(
          `[onTODeleted] attendance ${kept}건 보존 (공고 삭제와 무관한 기록)`
        );
      }
    }

    // ── 4. schedule_change_requests 삭제 ──
    for (let i = 0; i < appIds.length; i += 30) {
      const chunk = appIds.slice(i, i + 30);
      const reqSnaps = await Promise.all(
        chunk.map((appId) =>
          db.collection("schedule_change_requests")
            .where("applicationId", "==", appId)
            .get()
        )
      );
      const reqDocs = reqSnaps.flatMap((s) => s.docs);
      if (reqDocs.length > 0) {
        let batch = db.batch();
        let count = 0;
        for (const d of reqDocs) {
          batch.delete(d.ref);
          count++;
          if (count >= PAGE) {
            await batch.commit();
            batch = db.batch();
            count = 0;
          }
        }
        if (count > 0) await batch.commit();
      }
    }

    // ── 5. notifications 삭제 (toId 기준) ──
    if (businessId) {
      let last: FirebaseFirestore.DocumentSnapshot | undefined;
      while (true) {
        let q: FirebaseFirestore.Query = db.collection("notifications")
          .where("toId", "==", toId)
          .where("businessId", "==", businessId)
          .limit(PAGE);
        if (last) q = q.startAfter(last);
        const notifSnap = await q.get();
        if (notifSnap.empty) break;
        const batch = db.batch();
        notifSnap.docs.forEach((d) => batch.delete(d.ref));
        await batch.commit();
        if (notifSnap.docs.length < PAGE) break;
        last = notifSnap.docs[notifSnap.docs.length - 1];
      }
    }

    console.log(`[onTODeleted] cascade 완료: toId=${toId}, apps=${appIds.length}`);
  }
);

// ─── 10. callableRecalculateTOStats ──────────────────────────────────────────
export const callableRecalculateTOStats = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  async (request) => {
    const callerUid = requireAuth(request);

    const toId = request.data.toId as string | undefined;
    if (!toId || typeof toId !== "string") {
      throw new HttpsError("invalid-argument", "toId가 필요합니다.");
    }

    const toSnap = await db.collection("tos").doc(toId).get();
    if (!toSnap.exists) throw new HttpsError("not-found", "공고를 찾을 수 없습니다.");
    const toData = toSnap.data()!;
    const businessId = toData.businessId as string;
    const isFlexType = (toData.type as string | undefined) === "flex";
    const totalRequired = (toData.totalRequired as number) ?? 0;
    const toStatus = toData.status as string;

    // [R5-D2] 재집계는 TO 카운터를 다시 쓴다 — TO 를 만들 때와 같은 자격을
    //   요구한다. businessId 는 공고 문서에서 왔다(payload 아님).
    await srvAssertToAuthority(callerUid, businessId);

    // [M-6 수정 2026-07-15] 무제한 .get() → while 루프 페이지네이션으로 교체
    let totalPending = 0;
    let totalConfirmed = 0;
    // workType 단위 카운터 — workTypeConfirmedCounts (TO-level, non-flex)
    const workTypeConfirmedCounts: Record<string, number> = {};
    // [R10] 슬롯 단위 합계를 여기서 따로 모으지 않는다 — `srvSyncSlotCountersTx`
    //   가 쓰기 시점에 다시 센다(7차). 남아 있던 두 누산기는 읽는 곳이 없었다.
    // [Phase 8.1E.2B] legacy Application → wdId priority-based resolution (slot pre-load)
    const slotWorkDetailMap: Record<string, {wds: Record<string, unknown>[]; isNewSchema: boolean}> = {};
    const slotFailClosed = new Set<string>(); // new-schema slot + unresolved/ambiguous → workDetailCounts 미갱신
    let diagResolvedByWdId = 0, diagResolvedByComposite = 0, diagResolvedByTimeTriple = 0;
    let diagLegacyWorkTypeOnly = 0, diagAmbiguous = 0, diagUnresolved = 0;
    if (isFlexType) {
      const slotsPreSnap = await db.collection("tos").doc(toId).collection("slots").get();
      for (const sPreDoc of slotsPreSnap.docs) {
        const wds = (sPreDoc.data().workDetails as Record<string, unknown>[] | undefined) ?? [];
        const isNewSchema = wds.some(
          (wd) => typeof wd["wdId"] === "string" && (wd["wdId"] as string).length > 0
        );
        slotWorkDetailMap[sPreDoc.id] = {wds, isNewSchema};
      }
    }
    // [R9] 이 스캔으로 만든 합계의 신선도는 **첫 페이지를 읽은 시각**이다.
    //   뒤 페이지를 읽는 동안 앞 페이지의 원장이 바뀌어도 반영되지 않는다.
    let scanReadAt: FirebaseFirestore.Timestamp | undefined;
    {
      let lastApp2: FirebaseFirestore.DocumentSnapshot | undefined;
      while (true) {
        let q: FirebaseFirestore.Query = db.collection("applications")
          .where("toId", "==", toId)
          .where("businessId", "==", businessId)
          .limit(499);
        if (lastApp2) q = q.startAfter(lastApp2);
        const pageSnap = await q.get();
        if (!scanReadAt) scanReadAt = pageSnap.readTime;
        if (pageSnap.empty) break;
        for (const doc of pageSnap.docs) {
          const d = doc.data();
          const status = d.status as string | undefined;
          const selectedWorkType = d.selectedWorkType as string | undefined;
          // [Phase 8.1E.2A] INVITED도 pendingCount에 포함
          const isPending = (status === "PENDING" || status === "INVITED");
          if (isPending) totalPending++;
          // [R10] 좌석 정의는 한 벌이다 — 트리거(`countCommittedSeats`)와 같은 술어.
          //
          //   여기서는 `CONFIRMED_STATUSES` 만 셌다. 반납한 좌석
          //   (`staffingReleasedAt`)과 기간이 끝난 장기 약속이 정원을 계속
          //   차지했고, **경합이 전혀 없어도** 재집계가 트리거와 다른 값을 썼다
          //   (실측 R10-2: 원장 1 / 재집계 2, 그리고 fence stamp 가 최신이라
          //   그 틀린 값이 남았다).
          const occupiesSeat = !!status && CONFIRMED_STATUSES.includes(status) &&
            d.staffingReleasedAt == null && srvOccupiesSeatToday(doc);
          if (occupiesSeat) totalConfirmed++;
          if (!isFlexType && selectedWorkType && occupiesSeat) {
            workTypeConfirmedCounts[selectedWorkType] =
              (workTypeConfirmedCounts[selectedWorkType] ?? 0) + 1;
          }
          if (isFlexType) {
            const slotId = d.slotId as string | undefined;
            if (slotId && status && (isPending || CONFIRMED_STATUSES.includes(status))) {
              // [R10] 여기서 슬롯 단위 합계를 따로 모으던 두 변수(`slotStats`,
              //   `slotWorkDetailCounts`)를 지웠다. 7차에 슬롯 쓰기를
              //   `srvSyncSlotCountersTx` 로 옮긴 뒤로 **읽는 곳이 없었고**,
              //   좌석 반납을 보지 않는 옛 술어를 그대로 들고 있었다.
              //   죽은 채로 두면 다음 사람이 그 술어를 되살린다.
              //   남기는 것은 wdId 해석 진단뿐이다 — 응답으로 나간다.
              // [Phase 8.1E.5] slotWorkTypeCounts 제거 — workDetailCounts canonical
              // [Phase 8.1E.2B] wdId 우선순위 기반 resolution (legacy Application 포함)
              {
                // [R7-6] 해석은 공유 함수 하나로 — 트리거와 같은 규칙이다.
                const slotInfo = slotWorkDetailMap[slotId];
                const res = srvResolveAppWdId({
                  wdId: d.wdId as string | undefined,
                  workDetailId: d.workDetailId as string | undefined,
                  startTime: d.startTime as string | undefined,
                  endTime: d.endTime as string | undefined,
                  selectedWorkType: d.selectedWorkType as string | undefined,
                }, slotInfo);
                if (res.via === "wdId") diagResolvedByWdId++;
                else if (res.via === "composite") diagResolvedByComposite++;
                else if (res.via === "timeTriple") diagResolvedByTimeTriple++;
                else if (res.via === "uniqueWorkType") diagLegacyWorkTypeOnly++;
                else if (res.via === "ambiguous") {
                  diagAmbiguous++;
                  slotFailClosed.add(slotId);
                } else if (res.via === "unresolved") {
                  diagUnresolved++;
                  slotFailClosed.add(slotId);
                }
                // legacy slot (isNewSchema=false): resolvedWdId = undefined → workType aggregate only
              }
            }
          }
        }
        if (pageSnap.docs.length < 499) break;
        lastApp2 = pageSnap.docs[pageSnap.docs.length - 1];
      }
    }

    const toUpdate: Record<string, unknown> = {totalPending, totalConfirmed};
    const notClosed = toStatus !== "CLOSED" && toStatus !== "EXPIRED";
    // [INVITE-CAPACITY] 슬롯 공고의 FULL 은 합계가 아니라 슬롯 상태에서 정한다 —
    //   슬롯 재집계(아래) 뒤에 srvFlexToFullFromSlots 로 쓴다. 슬롯 없는
    //   공고만 공고 자체가 모집 단위다.
    if (notClosed && !isFlexType) {
      const shouldBeFull = totalRequired > 0 && totalConfirmed >= totalRequired;
      toUpdate.status = shouldBeFull ? "FULL" : "ACTIVE";
    }
    if (!isFlexType) {
      // [MEDIUM-RecalcTO] 기존 키도 0으로 초기화 — 업무유형 삭제/이동 후 잔여 카운터 방지
      const existingWtKeys = Object.keys((toData.workTypeConfirmedCounts as Record<string, number> | undefined) ?? {});
      const allWtKeys = new Set([...existingWtKeys, ...Object.keys(workTypeConfirmedCounts)]);
      for (const wt of allWtKeys) {
        toUpdate[`workTypeConfirmedCounts.${wt}`] = workTypeConfirmedCounts[wt] ?? 0;
      }
    }
    // [R9] 낡은 스냅샷이 최신을 덮지 않는다 — srvCommitToTotals 참고.
    //   이 함수는 사람이 부르는 복구 경로이고 스캔이 길다. 그 사이에 원장이
    //   바뀌면 트리거가 이미 더 최신 값을 썼을 수 있다 — 그때는 쓰지 않는다.
    const toTotalsApplied = await srvCommitToTotals(
      db.collection("tos").doc(toId),
      srvEarliestReadAt([scanReadAt]),
      toUpdate);
    if (!toTotalsApplied) {
      console.log(
        "[callableRecalculateTOStats] 공고 합계는 더 최신 값이 있어 건너뜀: " +
        toId);
    }

    if (isFlexType) {
      const slotsSnap = await db.collection("tos").doc(toId).collection("slots").get();
      // [R7-7] 슬롯별 카운터는 **트리거와 같은 transactional writer** 로 쓴다.
      //
      //   예전에는 위에서 계산한 스냅샷을 batch 로 무조건 썼다. 그 사이에
      //   원장이 바뀌면 낡은 값이 최신을 덮는다 — Emulator 에서 재현했다
      //   (지원서 482건으로 이 함수를 6.9초로 늘리고 그 사이 한 명을 취소하자,
      //   원장은 대기 1인데 카운터가 2 로 남았고 후속 이벤트가 없어 그대로였다).
      //
      //   쓰기 시점에 그 슬롯 범위를 다시 세면 낡은 스냅샷으로 쓰는 일이 없다.
      //   위의 TO 전체 스캔은 공고 합계용으로 남는다. 슬롯 수만큼 읽기가
      //   늘지만, 이 함수는 사람이 의도해서 부르는 복구 경로다.
      const failedSlots: string[] = [];
      for (const slotDoc of slotsSnap.docs) {
        try {
          await srvSyncSlotCountersTx(
            db.collection("tos").doc(toId), slotDoc.id, srvOccupiesSeatToday);
        } catch (e) {
          failedSlots.push(slotDoc.id);
          console.warn(
            "[callableRecalculateTOStats] 슬롯 재집계 실패: " + slotDoc.id, e);
        }
      }
      if (failedSlots.length > 0) {
        throw new HttpsError("internal",
          "일부 슬롯 재집계에 실패했습니다(" + failedSlots.length +
          "건). 다시 시도해주세요.");
      }
      // [INVITE-CAPACITY] 슬롯 status 를 다시 쓴 **뒤에** 공고 FULL 을 정한다.
      if (notClosed) {
        await srvSyncToStatusSafely(db.collection("tos").doc(toId), 0, 0,
          await srvFlexToFullFromSlots(db.collection("tos").doc(toId)));
      }
    }

    // [Phase 8.1E.2B] diagnostics — wdId resolution 결과 보고
    const diagnostics = {
      resolvedByWdId: diagResolvedByWdId,
      resolvedByComposite: diagResolvedByComposite,
      resolvedByTimeTriple: diagResolvedByTimeTriple,
      legacyWorkTypeOnly: diagLegacyWorkTypeOnly,
      ambiguous: diagAmbiguous,
      unresolved: diagUnresolved,
      slotFailClosed: slotFailClosed.size,
    };
    if (isFlexType) {
      console.log(`[callableRecalculateTOStats] wdId resolution diagnostics: ${JSON.stringify(diagnostics)}`);
    }
    // [R9] `applied=false` 는 실패가 아니다 — 더 최신 값이 이미 저장돼 있다는 뜻.
    //   슬롯·업무 카운터는 쓰기 시점에 다시 세므로 위와 무관하게 정확하다.
    return {success: true, applied: toTotalsApplied,
      totalPending, totalConfirmed, diagnostics};
  }
);

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  _syncTOCounters,
};
