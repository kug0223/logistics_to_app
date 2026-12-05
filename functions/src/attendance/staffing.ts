// attendance/staffing.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import {HttpsError, type CallableRequest} from "firebase-functions/v2/https";
import * as admin from "firebase-admin";
import {
  srvInviteRecruitClosureBlock,
  srvInviteUnitBlock,
  srvLongTermEligibleOnDay,
} from "../common/application";
import {srvShiftStartMsFrom} from "../common/attendance";
import {onCall} from "../common/callable";
import {db} from "../common/firebase";
import {CONFIRMED_STATUSES} from "../common/statuses";
import {srvKstDateNum, srvKstDayStartMs, srvKstWeekdayKo, kstDayStartMs, kstYmdCompact} from "../common/kst";
import {authorizeBusiness, requireAuth, srvAdminScope} from "../common/guard";

/**
 * 이 장기 공고가 그 날짜에 운영되는가.
 *
 * 기간 안에 있다는 것만으로 근무일이라고 단정하지 않는다 — workDays가
 * 있으면 그 요일에 해당해야 한다.
 * @param {Record<string, unknown>} toData 공고 문서
 * @param {number} dayNum YYYYMMDD
 * @param {string} dayWkd 요일 한글
 * @return {boolean} 그 날짜에 운영되면 true
 */
function srvContractActiveOnDay(
  toData: Record<string, unknown>,
  dayNum: number,
  dayWkd: string
): boolean {
  const rs = toData["rangeStart"] as admin.firestore.Timestamp | undefined;
  const re = toData["rangeEnd"] as admin.firestore.Timestamp | undefined;
  const startNum = rs ? srvKstDateNum(rs.toDate()) : 0;
  const endNum = re ? srvKstDateNum(re.toDate()) : 99991231;
  if (dayNum < startNum || dayNum > endNum) return false;
  const wd = toData["workDays"] as string[] | undefined;
  if (wd && wd.length > 0 && !wd.includes(dayWkd)) return false;
  return true;
}

/**
 * 그 날짜에 **자리를 차지하고 있는** 확정 지원서 수.
 *
 * 지원서마다 기간·요일·휴무일·추가근무일이 다르므로 전부 본다.
 * 기간 안에 있다는 이유만으로 그날 근무한다고 추정하지 않는다.
 *
 * [LONGTERM-DATE-ELIGIBILITY] 판정을 직접 하지 않고 공용 resolver에
 *   위임한다. 이전에는 퇴사 효력일과 확정일 보정을 몰라서, 이미 나간
 *   사람이 좌석을 계속 차지한 것으로 세고 그만큼 부족이 덜 보였다.
 * @param {admin.firestore.QueryDocumentSnapshot[]} appDocs 확정 지원서들
 * @param {number} dayNum YYYYMMDD
 * @param {string} dayWkd 요일 한글
 * @return {number} 그 날짜의 확정 인원
 */
function srvContractConfirmedOnDay(
  appDocs: admin.firestore.QueryDocumentSnapshot[],
  dayNum: number,
  dayWkd: string
): number {
  let n = 0;
  for (const appDoc of appDocs) {
    if (srvLongTermEligibleOnDay(appDoc.data(), dayNum, dayWkd).eligible) n++;
  }
  return n;
}

// ─── callableGetDayStaffingDetail ────────────────────────────────────────────
/**
 * [SYSTEM-INTEGRATION-R2] 하루치 FLEX 인력 현황 — wdId 단위 canonical rows.
 *
 * 왜 필요한가:
 *   Home의 `3명 부족 ›`은 DayApplicantsDialog로 들어간다. 그 다이얼로그는
 *   지원서에서 그룹을 만든다(_buildGroups). 그래서 **지원자가 한 명도 없는**
 *   모집 단위는 그룹 자체가 생기지 않고, 부족이 화면에서 사라지며 `인력 초대`
 *   버튼도 함께 사라진다. 부족이 가장 심한 상태에서 해결 수단이 없어진다.
 *
 *   부족은 지원서가 아니라 slot capacity에 속한 개념이므로, 지원서와 무관하게
 *   slot에서 직접 읽어야 한다.
 *
 * canonical join:
 *   slot.workDetails[].wdId ↔ slot.workDetailCounts[wdId]
 *   callableGetStaffingReadiness와 **같은 join**이다. Home의 `3명 부족`과
 *   다이얼로그의 `인력 초대 (3명 부족)`이 서로 다른 계산을 하지 않게 하려면
 *   한 곳에서만 세야 한다.
 *
 * scope: FLEX(slot) 전용. CONTRACT/장기는 슬롯이 없고 기존 지원서 기반 그룹이
 *   이미 그 경로를 덮는다. 여기서 임의로 날짜 전개를 새로 만들지 않는다.
 *
 * ERROR != ZERO: 실패는 throw. 빈 rows는 "그 날 FLEX 모집 단위가 없다"는 뜻이지
 *   "조회하지 못했다"가 아니다.
 *
 * Input : { businessId: string, dateMs: number }  // dateMs = KST 자정 instant
 * Output: { rows: Array<{toId, toTitle, slotId, wdId, workType, startTime,
 *           endTime, requiredCount, confirmedCount, pendingCount}> }
 * Auth  : authorizeBusiness(canManageTo) (충원은 TO 관리 권한)
 */
export const callableGetDayStaffingDetail = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  srvHandleGetDayStaffingDetail
);
/**
 * [BUNDLE1 · 관리자 홈 묶음] callableGetDayStaffingDetail 의 handler 본문 — **옮기기만 했다**(본문 한 글자도 바꾸지 않음).
 *   개별 endpoint 와 callableGetAdminHomeBundle 이 같은 함수를 부른다(권한·검증·응답이 갈라지지 않게).
 * @param {CallableRequest} request 요청(auth · data 만 쓴다)
 * @return {Promise<unknown>} 기존 endpoint 응답 그대로
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvHandleGetDayStaffingDetail(request: CallableRequest<any>) {
    const callerUid = requireAuth(request);

    const {businessId, dateMs} = (request.data ?? {}) as {
      businessId?: string; dateMs?: number;
    };
    if (!businessId || typeof businessId !== "string" || businessId.trim().length === 0) {
      throw new HttpsError("invalid-argument", "businessId가 필요합니다.");
    }
    if (typeof dateMs !== "number" || !Number.isFinite(dateMs)) {
      throw new HttpsError("invalid-argument", "dateMs가 필요합니다.");
    }

    // [R2 §30] 충원은 TO 관리 권한 — 지원 검토·승인·초대와 같은 capability.
    await authorizeBusiness(callerUid, businessId, {perm: "canManageTo"});

    const dayStart = admin.firestore.Timestamp.fromMillis(dateMs);
    const dayEnd =
      admin.firestore.Timestamp.fromMillis(dateMs + 24 * 3600 * 1000);

    // 공개된 적 있는 공고만 — DRAFT는 확정 지원서가 존재할 수 없어
    // required만 더해지고 부족이 통째로 유령이 된다.
    //
    // [R7-P1R.1 RESIDUAL-A] CLOSED를 population에 **되돌렸다**.
    //
    //   이 reader는 readiness와 다른 일을 한다. readiness는 "몇 명 더
    //   뽑아야 하는가"를 세므로 종료된 모집을 빼는 것이 맞다. 이 reader는
    //   관리자가 **그 날짜의 모집 단위를 직접 열었을 때** 무엇을 보여 줄지를
    //   정한다. 거기서 종료된 단위를 빼면 화면은 그 사실을 모르게 되고,
    //   `canonicalConfirmed == null` → `정원 확인 불가`로 떨어졌다.
    //
    //     CLOSED = 모집 종료 (아는 사실)
    //     UNKNOWN = 판단할 수 없음
    //
    //   둘은 다르다. 종료를 모른다고 말하면 관리자는 새로고침을 시도하고,
    //   그래도 같은 화면을 본다.
    //
    //   Home의 `부족 N`은 이 변경에 영향받지 않는다 — 그 수치는 readiness가
    //   만들고, 여기서 온 CLOSED row의 shortage는 0이다.
    //   지원자 0명인 CLOSED 단위로 **새 그룹을 세우지도 않는다**
    //   (클라이언트의 `if (row.isClosed) continue` — R2 FINAL 계약 유지).
    //
    // [R8-RESIDUAL-DAY-STAFFING-CLOSED-READ-AMPLIFICATION]
    //   이 변경으로 조회 대상이 DEV 기준 13 TO → 92 TO로 늘었다. 아래
    //   날짜 범위 사전 차단이 대부분을 걸러내지만, 실제 read 수와 지연은
    //   측정하지 않았다. R8 final residual/performance review에서
    //   read count · latency · prefilter 효과를 재측정한다.
    //
    //   correctness를 위해 CLOSED를 다시 silent exclusion으로 되돌리지
    //   않는다 — 그러면 `모집 종료`가 다시 `정원 확인 불가`가 된다.
    const tosSnap = await db.collection("tos")
      .where("businessId", "==", businessId)
      .where("status", "in", ["ACTIVE", "SCHEDULED", "FULL", "CLOSED"])
      .get();

    const flexTOs: Array<{
      toId: string; title: string; closed: boolean; data: Record<string, unknown>;
    }> = [];
    // [R7-P1-PRODUCT] 장기(contract) 공고도 이 날짜의 모집 단위다.
    //
    //   여기서 `type !== "flex" → continue` 한 줄로 장기를 버리고 있었다.
    //   Home(callableGetStaffingReadiness)은 장기의 부족을 세므로, 관리자가
    //   `부족 1 ›`을 누르고 들어오면 그 부족을 만든 대상이 화면에 없었다.
    //   충원이 가장 필요한 상태에서 충원 수단이 사라지는 경로다.
    const contractTOs: Array<{
      toId: string; title: string; data: Record<string, unknown>;
    }> = [];
    for (const toDoc of tosSnap.docs) {
      const d = toDoc.data();
      if (d["isDeleted"] === true) continue;
      const toType = (d["type"] as string | undefined) ?? "";
      const toTitle = (d["title"] as string | undefined) ?? "";
      // [R7-P1R.1] 공고 단위 종료 — 슬롯 문서가 아직 갱신되기 전에도 참이다.
      const toLevelClosed = d["isManualClosed"] === true ||
        (d["status"] as string | undefined) === "CLOSED";
      if (toType === "flex") {
        // [R7-P1R.1] 날짜 범위 밖이면 이 날짜에 슬롯이 있을 수 없다.
        //
        //   CLOSED를 population에 되돌리면서 대상 TO가 13건에서 92건으로
        //   늘었다. 각 TO마다 슬롯 subcollection을 하루치 조회하므로
        //   그대로 두면 다이얼로그 한 번 여는 비용이 몇 배가 된다.
        //
        //   rangeStart/rangeEnd가 **둘 다 있을 때만** 거른다. 없으면
        //   거르지 않는다 — 모르는 것을 근거로 빼면 그게 곧 silent
        //   exclusion이다(fail-open).
        const fRs = d["rangeStart"] as admin.firestore.Timestamp | undefined;
        const fRe = d["rangeEnd"] as admin.firestore.Timestamp | undefined;
        if (fRs && fRe) {
          const dayNum0 = srvKstDateNum(new Date(dateMs));
          if (dayNum0 < srvKstDateNum(fRs.toDate()) ||
              dayNum0 > srvKstDateNum(fRe.toDate())) {
            continue;
          }
        }
        flexTOs.push({toId: toDoc.id, title: toTitle, closed: toLevelClosed, data: d});
      } else if (toType === "contract") {
        contractTOs.push({toId: toDoc.id, title: toTitle, data: d});
      }
    }

    type DsRow = {
      toId: string; toTitle: string; slotId: string; wdId: string;
      workType: string; startTime: string; endTime: string;
      requiredCount: number; confirmedCount: number; pendingCount: number;
      // [R2 FINAL] 이 모집 단위가 종료됐는가. 정원이 찬 것과 다르다 —
      //   `필요 5 확정 2 종료`는 `모두 찼다`가 아니라 `더 이상 뽑지 않는다`다.
      isClosed: boolean;
      // [INVITE-CLOSURE-PROJECTION] 이 단위에 이미 발송된 초대가 끝났는가(수락
      //   tx 와 같은 판정). 공개 모집 종료(isClosed)와 별개다.
      inviteEnded: boolean;
      // [INVITE-TERMINAL] 지금 새 초대를 보낼 수 있는가(서버 시계·단위 판정). 화면 힌트.
      inviteOpen: boolean;
      // [R7-P1-PRODUCT] 장기 공고의 모집 단위인가.
      //   화면은 단기와 같은 mental model로 그리되, 슬롯이 없다는 사실
      //   (slotId 없음)과 초대 경로가 다르다는 것을 알아야 한다.
      isLongTerm: boolean;
      // [R7-P1R §14] 장기 초대에 필요한 약속 context.
      //
      //   클라이언트가 TO 문서를 따로 읽어 조립하면 같은 사실의 두 번째
      //   출처가 생긴다. 이 reader는 이미 TO를 읽었으므로 여기서 실어 준다.
      //   단기에서는 null/빈 배열이다 — 해당 개념이 없다.
      workEndDateMs: number | null;
      workDays: string[];
    };
    const rows: DsRow[] = [];

    // Promise.all — 한 TO라도 실패하면 전체 throw.
    // 일부만 센 부족을 '전체 현황'으로 내려보내지 않는다.
    await Promise.all(flexTOs.map(async (to) => {
      const slotsSnap = await db
        .collection("tos").doc(to.toId).collection("slots")
        .where("date", ">=", dayStart)
        .where("date", "<", dayEnd)
        .get();

      for (const slotDoc of slotsSnap.docs) {
        const sd = slotDoc.data();
        // [R2 FINAL] `sd["isClosed"]`를 보던 자리다. 그런 필드는 슬롯 문서에
        //   존재하지 않는다 — 마감은 `isManualClosed` + `status:"closed"`로
        //   기록된다(callableCloseSlots). 즉 이 가드는 한 번도 동작한 적이 없고,
        //   종료된 모집 단위가 계속 `N명 부족`으로 세어지며 `인력 초대` CTA까지
        //   달고 있었다. canonical 신호로 바꾸되 건너뛰지는 않는다 —
        //   건너뛰면 관리자는 그 초대가 왜 수락되지 않는지 알 수 없다(UNKNOWN).
        // [R7-P1R.1] 공고 전체 종료도 이 슬롯의 종료다. 다만 **다른 날짜를**
        //   닫지는 않는다 — 이 값은 이 슬롯 row에만 실린다.
        const slotClosed = to.closed ||
          sd["isManualClosed"] === true || sd["status"] === "closed";
        const wdc = (sd["workDetailCounts"] as Record<string, {
          confirmedCount?: number; pendingCount?: number;
        }> | undefined) ?? {};
        const rawWDs = (sd["workDetails"] as unknown[] | undefined) ?? [];

        for (const raw of rawWDs) {
          if (typeof raw !== "object" || raw === null) continue;
          const w = raw as Record<string, unknown>;
          const wdId = ((w["wdId"] as string | undefined) ?? "").trim();
          if (wdId.length === 0 || !(wdId in wdc)) {
            // [R0 계약] DATA CONTRACT ERROR != ZERO — 조용히 건너뛰면
            // 그 모집 단위의 부족이 사라져 '충원할 것이 없다'가 된다.
            throw new HttpsError(
              "failed-precondition",
              "[dayStaffingDetail] WORKDETAIL_CONTRACT_BROKEN: " +
              `TO ${to.toId} slot ${slotDoc.id} wdId "${wdId}"`
            );
          }
          rows.push({
            toId: to.toId,
            toTitle: to.title,
            slotId: slotDoc.id,
            wdId,
            workType: (w["workType"] as string | undefined) ?? "",
            startTime: (w["startTime"] as string | undefined) ?? "",
            endTime: (w["endTime"] as string | undefined) ?? "",
            requiredCount: Math.max(
              0, (w["requiredCount"] as number | undefined) ?? 0),
            confirmedCount: Math.max(0, wdc[wdId]?.confirmedCount ?? 0),
            pendingCount: Math.max(0, wdc[wdId]?.pendingCount ?? 0),
            // 슬롯 전체 종료 또는 이 업무만 종료 — WorkDetailData.isClosed와 같은 판정.
            isClosed: slotClosed ||
              w["isManualClosed"] === true || w["closedAt"] != null,
            // [INVITE-CLOSURE-PROJECTION] 이 단위의 **이미 발송된 초대**가 끝났는가.
            //   isClosed(공개 모집 종료)와 다르다 — 공개 지원 접수의 자동 마감은
            //   초대를 끝내지 않는다. 판정은 수락 tx 와 같은 함수다.
            inviteEnded: srvInviteRecruitClosureBlock(to.data, sd, wdId) != null,
            // [INVITE-TERMINAL] 지금 **새 초대**를 보낼 수 있는가 — 서버 시계 기준.
            //   공개 지원이 자동 마감돼도 근무 시작 전·자리 있음·효력 종료 아님이면
            //   관리자의 비공개 인력 제안은 열려 있다. 화면 힌트일 뿐이고,
            //   callableInviteWorker 가 같은 판정(srvInviteUnitBlock)과 근무 시작을
            //   보낼 때 다시 본다.
            inviteOpen: (() => {
              const dayTs = sd["date"] as admin.firestore.Timestamp | undefined;
              if (!dayTs || typeof dayTs.toMillis !== "function") return false;
              const startMs = srvShiftStartMsFrom(
                srvKstDayStartMs(dayTs.toMillis()), w["startTime"]);
              if (startMs == null || Date.now() >= startMs) return false;
              return srvInviteUnitBlock(to.data, sd, wdId) == null;
            })(),
            isLongTerm: false,
            workEndDateMs: null,
            workDays: [],
          });
        }
      }
    }));

    // ── [R7-P1-PRODUCT] 장기 공고 — 날짜 전개 기반 ──────────────────────
    //
    //   판정식은 callableGetStaffingReadiness와 **같은 함수**를 쓴다
    //   (srvContractActiveOnDay / srvContractConfirmedOnDay). 여기서 다시
    //   쓰면 Home과 이 화면이 또 갈라진다.
    //
    //   슬롯이 없으므로 slotId는 빈 문자열이다. 그것이 이 모집 단위를
    //   식별하지 못한다는 뜻은 아니다 — 장기의 canonical target은
    //   `toId × wdId`이고, 슬롯은 애초에 존재하지 않는 개념이다.
    const dsDayDate = new Date(dateMs);
    const dsDayNum = srvKstDateNum(dsDayDate);
    const dsDayWkd = srvKstWeekdayKo(dsDayDate);

    await Promise.all(contractTOs.map(async (to) => {
      if (!srvContractActiveOnDay(to.data, dsDayNum, dsDayWkd)) return;

      const rawWDs = (to.data["workDetails"] as unknown[] | undefined) ?? [];
      if (rawWDs.length === 0) return;

      const appsSnap = await db.collection("applications")
        .where("toId", "==", to.toId)
        .where("status", "in", CONFIRMED_STATUSES)
        .get();
      const confirmedOnDay =
        srvContractConfirmedOnDay(appsSnap.docs, dsDayNum, dsDayWkd);

      const pendingSnap = await db.collection("applications")
        .where("toId", "==", to.toId)
        .where("status", "==", "PENDING")
        .get();

      // 공고 단위 마감 — 장기에는 슬롯 마감이라는 개념이 없다.
      const toClosed = to.data["isManualClosed"] === true ||
        (to.data["status"] as string | undefined) === "CLOSED";

      // [R7-P1R §14] 장기 초대 snapshot에 필요한 약속 범위.
      const dsRangeEnd =
        to.data["rangeEnd"] as admin.firestore.Timestamp | undefined;
      const dsWorkDays =
        (to.data["workDays"] as string[] | undefined) ?? [];

      // 확정 인원은 공고 단위로 센다(지원서에 wdId가 없을 수 있다).
      // 업무가 여럿이면 첫 업무에만 싣지 않는다 — 그러면 나머지 업무가
      // 전원 미충원으로 보인다. 업무별 확정을 가를 수 없을 때는 그 사실을
      // 숨기지 말고 wdId 기준으로 나눠 센다.
      const byWdConfirmed = new Map<string, number>();
      // [1846 · SERVER-MERGE-1 §3차] DEV 10-23 GetDayStaffingDetail(lib 6887d6c3) 변경을 옮겼다 — 그 날 근무 대상이 아닌
      //   장기 확정(휴무·퇴사 뒤·요일 밖)은 업무별 인원에서 빼고, 분리 가능 여부(canSplit)는 wdId 를 가진 확정이 하나라도 있었는지로 본다
      //   (전부 비대상이라 0명이어도 업무별로 0을 보인다 — 한 행에 몰아 합치지 않음).
      let dsAnyWdId = false;
      for (const a of appsSnap.docs) {
        const ad = a.data();
        const k = ((ad["wdId"] as string | undefined) ?? "").trim();
        if (k.length === 0) continue;
        dsAnyWdId = true;
        if (!srvLongTermEligibleOnDay(ad, dsDayNum, dsDayWkd).eligible) continue;
        byWdConfirmed.set(k, (byWdConfirmed.get(k) ?? 0) + 1);
      }
      const byWdPending = new Map<string, number>();
      for (const a of pendingSnap.docs) {
        const ad = a.data();
        const k = ((ad["wdId"] as string | undefined) ?? "").trim();
        if (k.length === 0) continue;
        byWdPending.set(k, (byWdPending.get(k) ?? 0) + 1);
      }
      const canSplit = rawWDs.length > 1 && dsAnyWdId;

      for (const raw of rawWDs) {
        if (typeof raw !== "object" || raw === null) continue;
        const w = raw as Record<string, unknown>;
        const wdId = ((w["wdId"] as string | undefined) ?? "").trim();
        rows.push({
          toId: to.toId,
          toTitle: to.title,
          slotId: "",
          wdId,
          workType: (w["workType"] as string | undefined) ?? "",
          startTime: (w["startTime"] as string | undefined) ?? "",
          endTime: (w["endTime"] as string | undefined) ?? "",
          requiredCount: Math.max(
            0, (w["requiredCount"] as number | undefined) ?? 0),
          confirmedCount: canSplit && wdId.length > 0 ?
            (byWdConfirmed.get(wdId) ?? 0) :
            confirmedOnDay,
          pendingCount: canSplit && wdId.length > 0 ?
            (byWdPending.get(wdId) ?? 0) :
            pendingSnap.size,
          isClosed: toClosed ||
            w["isManualClosed"] === true || w["closedAt"] != null,
          // 장기 초대의 종료 판정도 수락 tx 와 같다(공고 단위만 본다).
          inviteEnded: srvInviteRecruitClosureBlock(to.data, undefined, undefined) != null,
          // 장기 초대는 이 화면의 다른 경로가 맡는다 — 여기서는 열지 않는다.
          inviteOpen: false,
          isLongTerm: true,
          workEndDateMs: dsRangeEnd ? dsRangeEnd.toMillis() : null,
          workDays: dsWorkDays,
        });
      }
    }));

    return {rows};
}

// ═══════════════════════════════════════════════════════════════════════════════
// PHASE 1 — Admin Home Summary Data Layer
// callableGetAdminHomeSummary + private server helpers
// client-supplied businessIds 신뢰 금지 — auth uid 기반 scope 서버 결정
// ═══════════════════════════════════════════════════════════════════════════════

// ─── KST 날짜 유틸 ───────────────────────────────────────────────────────────

/** KST 오늘 자정을 UTC 기준 Date로 반환 */
function srvHomeKSTMidnight(): Date {
  return new Date(kstDayStartMs(Date.now()));
}

/** UTC Date → YYYYMMDD 문자열 (KST 기준, attendance doc ID용) */
function srvHomeDateStr(utcDate: Date): string {
  return kstYmdCompact(utcDate.getTime());
}

/** UTC Date → YYYY-MM-DD 레이블 (KST 기준, oldestDate 리포팅용) */
function srvHomeDateLabel(utcDate: Date): string {
  const s = srvHomeDateStr(utcDate);
  return `${s.slice(0, 4)}-${s.slice(4, 6)}-${s.slice(6, 8)}`;
}

// ─── Staffing Readiness (D0~D+7) ────────────────────────────────────────────
/**
 * callableGetStaffingReadiness — Home 인력 블록용 D0~D+7 staffing 현황
 *
 * scope:     서버 결정 (client-supplied businessIds 신뢰 금지)
 * SubAdmin:  selectedBusinessId server-validated + canManageTo || canManageWorkers gate
 * OWNER:     uid.managedBusinessIds 전체 집계 (selectedBusinessId 무시)
 *
 * Flex TO:   slot.workDetailCounts[wdId].confirmedCount — per-wdId 부족분 합산
 *            shortage = Σ max(wd.requiredCount - confirmed, 0) per wdId
 *            (초과확정 wdId의 surplus가 다른 wdId 부족분을 상쇄하지 않음)
 * Contract TO: CONFIRMED + CONTRACT_PENDING application 날짜 전개
 *            shortage = max(totalRequired - confirmedOnDay, 0) per TO per day
 *
 * PENDING:   secondary signal only — capacity 계산 미포함
 * 거짓 0:    쿼리 실패 시 available:false 반환 — 0과 "데이터 없음" 구분
 */
export const callableGetStaffingReadiness = onCall(
  {region: "asia-northeast3", enforceAppCheck: true},
  srvHandleGetStaffingReadiness
);
/**
 * [BUNDLE1 · 관리자 홈 묶음] callableGetStaffingReadiness 의 handler 본문 — **옮기기만 했다**(본문 한 글자도 바꾸지 않음).
 *   개별 endpoint 와 callableGetAdminHomeBundle 이 같은 함수를 부른다(권한·검증·응답이 갈라지지 않게).
 * @param {CallableRequest} request 요청(auth · data 만 쓴다)
 * @return {Promise<unknown>} 기존 endpoint 응답 그대로
 */
// eslint-disable-next-line @typescript-eslint/no-explicit-any
async function srvHandleGetStaffingReadiness(request: CallableRequest<any>) {
    const uid = requireAuth(request);

    // ── 1. 사용자 문서 — role + businessIds 서버 결정 ──────────────────────
    const userSnap = await db.collection("users").doc(uid).get();
    if (!userSnap.exists) throw new HttpsError("not-found", "사용자를 찾을 수 없습니다.");
    const userData = userSnap.data()!;

    // [J01] 범위 = 후보(관리 목록 ∪ 두 배정 필드)마다 그 사업장과의 관계로 인가(srvAdminScope) — 역할 이름으로 범위·플래그를
    //   고르지 않는다. 소유자·adminIds 는 그대로, 하위 관리자는 canManageTo || canManageWorkers(기존 OR 보존).
    //   하위 관리자 전용 계정은 selectedBusinessId 로 좁힐 수 있다(OWNER scope 는 인자 무시 — 지금 그대로).
    //   읽기 실패는 그대로 던진다(빈 범위로 바꾸지 않음).
    const {selectedBusinessId} = (request.data ?? {}) as {selectedBusinessId?: string};
    const {businessIds} = await srvAdminScope(uid, userData, selectedBusinessId,
      {anyPerm: ["canManageTo", "canManageWorkers"]});
    if (businessIds.length === 0) {
      // [CROSS-DOMAIN-R5.1] 여기의 `available`은 권한 플래그가 아니라
      //   **조회에 성공했는가**다(AH-V2-03.1 — 부분 실패를 false로 알리는 용도).
      //   권한 0개는 조회 실패가 아니라 scope가 빈 것이므로 true를 유지한다.
      //   Task 단위 권한 표현은 callableGetAdminHomeSummary의
      //   actions.*.available이 따로 맡는다.
      //   다만 홈 인력 블록이 이 empty를 `부족 없음`처럼 읽히게 하는지는
      //   별개 문제다 → [CORRECTION-READINESS-SCOPE-COPY]
      return {available: true, partial: false, failedBusinessCount: 0, days: []};
    }

    // ── 3. D0~D+7 날짜 배열 (KST) ─────────────────────────────────────────
    const todayKSTMidnight = srvHomeKSTMidnight();
    const todayMs = todayKSTMidnight.getTime();
    const N_DAYS = 8; // D0~D+7 포함

    // [R7-P1-PRODUCT] 공용 helper로 위임한다.
    //   callableGetDayStaffingDetail이 같은 판정을 해야 하는데 이 두 식이
    //   이 함수 안의 지역 const라 닿을 수 없었다. 복사본을 만드는 대신
    //   module-level로 올렸다 — 두 reader가 같은 날짜 규칙을 쓴다.
    const srfKstDateNum = srvKstDateNum;
    const srfKstWeekdayKo = srvKstWeekdayKo;

    const dateDates: Date[] = [];
    const dateLabels: string[] = [];
    const dateDateNums: number[] = [];
    for (let i = 0; i < N_DAYS; i++) {
      const d = new Date(todayMs + i * 24 * 3600 * 1000);
      dateDates.push(d);
      dateLabels.push(srvHomeDateLabel(d));
      dateDateNums.push(srfKstDateNum(d));
    }

    const d0Ts  = admin.firestore.Timestamp.fromDate(todayKSTMidnight);
    const d7EndTs = admin.firestore.Timestamp.fromMillis(todayMs + N_DAYS * 24 * 3600 * 1000);

    // ── 4. 사업장명 일괄 조회 ─────────────────────────────────────────────
    const bizNameMap: Record<string, string> = {};
    const bizSnaps = await Promise.allSettled(
      businessIds.map((bizId) => db.collection("businesses").doc(bizId).get())
    );
    bizSnaps.forEach((r, i) => {
      if (r.status === "fulfilled" && r.value.exists) {
        const bd = r.value.data()!;
        bizNameMap[businessIds[i]] =
          (bd["businessName"] as string | undefined) ??
          (bd["name"] as string | undefined) ??
          businessIds[i];
      } else {
        bizNameMap[businessIds[i]] = businessIds[i];
      }
    });

    // ── 5. 사업장별 병렬 처리 ─────────────────────────────────────────────
    interface SrfDayAcc {
      required:  number;
      confirmed: number;
      shortage:  number;
      pending:   number; // 합산 중간값 — pendingAvailable=false 시 최종 null
    }
    interface SrfBizResult {
      bizId:            string;
      success:          boolean; // false → 주요 staffing 쿼리 실패 → available:false
      pendingAvailable: boolean; // false → pending 쿼리 실패 → pendingCount:null (ERROR≠ZERO)
      days:             SrfDayAcc[];
      // [HOME-V2-08B.2] Home lifecycle signal — 화면 분기용이지 KPI가 아니다.
      // publishedCount: 살아있는 SCHEDULED+ACTIVE+FULL 수
      // hasDraft: 살아있는 DRAFT가 하나라도 있는가
      publishedCount: number;
      hasDraft: boolean;
    }

    const bizResults = await Promise.allSettled(
      businessIds.map(async (bizId): Promise<SrfBizResult> => {
        const dayAcc: SrfDayAcc[] = Array.from({length: N_DAYS}, () => ({
          required: 0, confirmed: 0, shortage: 0, pending: 0,
        }));
        let success          = true;
        let pendingAvailable = true; // pending 쿼리 성공 여부 (secondary signal)

        // ── 5a. TO 목록 조회 (ACTIVE | SCHEDULED | FULL, isDeleted != true) ─────
        //
        // [HOME-V2-08B.2] FULL을 population에 넣는다.
        //
        // syncTOStats(applications onDocumentWritten)가 인원이 차는 순간 TO를
        // 자동으로 FULL로 바꾼다 — ACTIVE는 IMMUTABLE_TO_STATUSES에 없다.
        // 즉 FULL은 예외가 아니라 "모집이 성공적으로 끝난" 일상적 상태다.
        // 그런데 이 쿼리가 FULL을 빼고 있어서, 그 TO의 required와 confirmed가
        // **둘 다** 집계에서 사라졌다. 오늘 근무가 전부 충원되면 required가 0이
        // 되어 hasTodayTarget이 false가 되고, Home은 `오늘 예정된 인력 운영이
        // 없어요`라고 말하면서 바로 아래에 `현재 출근 6/6`을 함께 보여줬다
        // (출근 수치는 applications를 직접 읽어 TO status와 무관하다).
        // 운영이 잘될수록 Home이 비어 보이는 구조였다.
        //
        // DRAFT는 넣지 않는다. 공개된 적 없는 공고에는 확정 지원서가 없으므로
        // required만 더해지고 confirmed가 0이라 shortage 전량이 유령으로 잡힌다.
        const tosSnap = await db.collection("tos")
          .where("businessId", "==", bizId)
          .where("status", "in", ["ACTIVE", "SCHEDULED", "FULL"])
          .get();

        type WdEntry = {id: string; required: number};
        interface FlexTO  { toId: string; wds: WdEntry[] }
        interface ContractTO {
          toId:        string;
          wds:         WdEntry[];
          totalRequired: number;
          rangeStart?: admin.firestore.Timestamp;
          rangeEnd?:   admin.firestore.Timestamp;
          workDays?:   string[];
        }

        const flexTOs:     FlexTO[]     = [];
        const contractTOs: ContractTO[] = [];
        // [HOME-V2-08B.2] publishedPostingCount — 위 population을 그대로 센다.
        //   FULL이 합류했으므로 이 집합이 곧 SCHEDULED+ACTIVE+FULL이다.
        //   별도 조회 없이 같은 루프에서 얻으므로 추가 read가 0이다.
        let publishedCount = 0;

        for (const toDoc of tosSnap.docs) {
          const d = toDoc.data();
          if (d["isDeleted"] === true) continue; // soft delete
          publishedCount++;
          const toType = (d["type"] as string | undefined) ?? "";
          const rawWDs = (d["workDetails"] as unknown[] | undefined) ?? [];
          // [SYSTEM-INTEGRATION-R0] 이 배열은 **CONTRACT 전용**이다.
          //
          //   이전에는 `w["id"]`를 읽고 `id.length > 0`으로 걸렀다. 그런데
          //   WorkDetailData.toMap()이 내보내는 키는 `workType`·`requiredCount`와
          //   (있을 때만) `wdId`이고 `id`는 스키마에 존재하지 않는다. 그래서
          //   모든 workDetail이 필터에서 탈락했고, FLEX는 빈 배열을 돌아
          //   required가 한 번도 더해지지 않았으며 CONTRACT는 totalRequired가 0이라
          //   `if (to.totalRequired === 0) return;`에서 즉시 반환됐다.
          //   결과적으로 이 callable은 **어떤 TO에 대해서도** 0이 아닌 required를
          //   만들어낼 수 없었다. 공고 목록은 같은 필드를 필터 없이 읽어 `필요 30`을
          //   보여주는데 Home은 `예정된 근무 없음`이라고 말하는 모순이 여기서 났다.
          //
          //   FLEX는 여기서 식별자를 얻지 않는다 — TO-level workDetails에는 wdId가
          //   없고(서버는 slot 생성 때만 generateWdId()를 돌린다), 슬롯마다 독립
          //   wdId가 발급되므로 TO 한 벌로는 어떤 날짜의 counter와도 join할 수 없다.
          //   canonical join은 5b에서 slot 자신의 workDetails로 수행한다.
          const wds: WdEntry[] = rawWDs
            .filter((w): w is Record<string, unknown> =>
              typeof w === "object" && w !== null)
            .map((w) => ({
              id:       ((w["wdId"] as string | undefined) ?? "").trim(),
              required: Math.max(0, (w["requiredCount"] as number | undefined) ?? 0),
            }));

          if (toType === "flex") {
            flexTOs.push({toId: toDoc.id, wds});
          } else if (toType === "contract") {
            contractTOs.push({
              toId:          toDoc.id,
              wds,
              totalRequired: wds.reduce((s, w) => s + w.required, 0),
              rangeStart:    d["rangeStart"]  as admin.firestore.Timestamp | undefined,
              rangeEnd:      d["rangeEnd"]    as admin.firestore.Timestamp | undefined,
              workDays:      d["workDays"]    as string[] | undefined,
            });
          }
        }

        // ── 5b. Flex TOs: 슬롯 기반 per-wdId 인원 집계 ──────────────────
        const flexResults = await Promise.allSettled(
          flexTOs.map(async (to) => {
            const slotsSnap = await db
              .collection("tos").doc(to.toId).collection("slots")
              .where("date", ">=", d0Ts)
              .where("date", "<", d7EndTs)
              .get();

            for (const slotDoc of slotsSnap.docs) {
              const sd = slotDoc.data();
              const slotTs = sd["date"] as admin.firestore.Timestamp | undefined;
              if (!slotTs) continue;

              // 슬롯 날짜 → day index (KST 자정 UTC 기반)
              const dayIdx = Math.round(
                (slotTs.toMillis() - todayMs) / (24 * 3600 * 1000)
              );
              if (dayIdx < 0 || dayIdx >= N_DAYS) continue;

              const wdc = (sd["workDetailCounts"] as
                Record<string, {confirmedCount?: number}> | undefined) ?? {};

              // [SYSTEM-INTEGRATION-R2.4 §4/§19] 종료된 모집 단위는 부족이 아니다.
              //
              //   callableGetDayStaffingDetail은 슬롯/업무 종료를 읽어 shortage를
              //   0으로 만들고 충원 CTA도 내린다. 이 reader가 같은 사실을 보지
              //   않으면 Home은 `3명 부족`이라 말하고 같은 날짜를 연 다이얼로그는
              //   `모집 종료`라고 말한다 — 같은 근무에 truth가 둘이 된다.
              //   required·confirmed는 그대로 보고하고 shortage만 0이다
              //   (DayStaffingRow.shortage와 같은 계약).
              const slotClosed =
                sd["isManualClosed"] === true || sd["status"] === "closed";

              // [SYSTEM-INTEGRATION-R0] canonical join — **같은 슬롯 문서 안에서** 한다.
              //   slot.workDetails[].wdId ↔ slot.workDetailCounts[wdId]
              //   필요 인원도 슬롯 자신의 requiredCount를 쓴다. 날짜마다 workDetail
              //   구성이 다를 수 있으므로 TO 한 벌을 모든 날짜에 적용하면 안 된다.
              //   슬롯은 이미 읽은 문서라 추가 read가 0이다.
              const rawSlotWDs =
                (sd["workDetails"] as unknown[] | undefined) ?? [];
              const slotWds = rawSlotWDs
                .filter((w): w is Record<string, unknown> =>
                  typeof w === "object" && w !== null)
                .map((w) => ({
                  wdId: ((w["wdId"] as string | undefined) ?? "").trim(),
                  required: Math.max(
                    0, (w["requiredCount"] as number | undefined) ?? 0),
                  // 업무 단위 종료도 슬롯 종료와 같다 (WorkDetailData.isClosed).
                  closed: slotClosed ||
                    w["isManualClosed"] === true || w["closedAt"] != null,
                }));

              // per-wdId shortage 합산 — 초과확정 wdId surplus는 다른 wdId 부족분 상쇄 금지
              for (const wd of slotWds) {
                if (wd.wdId.length === 0 || !(wd.wdId in wdc)) {
                  // [SYSTEM-INTEGRATION-R0] DATA CONTRACT ERROR ≠ ZERO.
                  //   이전에는 조용히 skip했다. 그러면 required가 빠진 채로 정상
                  //   응답이 되어 Home이 `예정된 근무 없음`·`전원 충원` 같은 **부정
                  //   주장**을 하게 된다 — 확인하지 못한 것을 없다고 말하는 것이다.
                  //   throw하면 이 사업장이 success=false가 되어 available/partial로
                  //   내려가고, 클라이언트의 기존 error·partial 표면이 처리한다.
                  throw new Error(
                    "[staffingReadiness] WORKDETAIL_CONTRACT_BROKEN: " +
                    `TO ${to.toId} slot ${slotDoc.id} wdId "${wd.wdId}" ` +
                    `(counts keys: ${Object.keys(wdc).join(",")})`
                  );
                }
                const cnt = wdc[wd.wdId]?.confirmedCount ?? 0;
                const confirmed = Math.max(0, cnt);
                // 종료된 단위는 채울 수 없으므로 부족이 아니다.
                const shortage  = wd.closed ?
                  0 : Math.max(0, wd.required - confirmed);
                dayAcc[dayIdx].required  += wd.required;
                dayAcc[dayIdx].confirmed += confirmed;
                dayAcc[dayIdx].shortage  += shortage;
              }
            }
          })
        );
        flexResults.forEach((r, i) => {
          if (r.status === "rejected") {
            console.error(`[staffingReadiness] ${bizId} flex TO ${flexTOs[i].toId} slot 실패:`, r.reason);
            success = false;
          }
        });

        // ── 5c. Contract TOs: 날짜 전개 기반 인원 집계 ──────────────────
        const contractResults = await Promise.allSettled(
          contractTOs.map(async (to) => {
            if (to.totalRequired === 0) return;

            // 확정 지원서 조회
            const appsSnap = await db.collection("applications")
              .where("toId", "==", to.toId)
              .where("status", "in", CONFIRMED_STATUSES)
              .get();

            const toRangeStartNum = to.rangeStart
              ? srfKstDateNum(to.rangeStart.toDate()) : 0;
            const toRangeEndNum = to.rangeEnd
              ? srfKstDateNum(to.rangeEnd.toDate()) : 99991231;

            for (let i = 0; i < N_DAYS; i++) {
              const dayNum = dateDateNums[i];
              const dayWkd = srfKstWeekdayKo(dateDates[i]);

              // TO 활성 여부: rangeStart..rangeEnd + workDays
              if (dayNum < toRangeStartNum || dayNum > toRangeEndNum) continue;
              if (to.workDays && to.workDays.length > 0 &&
                  !to.workDays.includes(dayWkd)) continue;

              dayAcc[i].required += to.totalRequired;

              // 해당 날짜에 활성인 확정 지원서 수.
              // [LONGTERM-DATE-ELIGIBILITY] 여기에도 같은 판정의 사본이
              //   있었다 — 퇴사 효력일과 확정일 보정을 몰라서, 홈의 부족
              //   숫자가 하루 상세 화면과 다르게 나올 수 있었다.
              //   같은 질문이므로 같은 함수에 묻는다.
              const confirmedOnDay =
                srvContractConfirmedOnDay(appsSnap.docs, dayNum, dayWkd);

              dayAcc[i].confirmed += confirmedOnDay;
              dayAcc[i].shortage  += Math.max(0, to.totalRequired - confirmedOnDay);
            }
          })
        );
        contractResults.forEach((r, i) => {
          if (r.status === "rejected") {
            console.error(`[staffingReadiness] ${bizId} contract TO ${contractTOs[i].toId} 실패:`, r.reason);
            success = false;
          }
        });

        // ── 5d. Pending 지원서 (secondary signal) — 실패 시 pendingAvailable=false ──
        // ERROR ≠ ZERO 원칙: 쿼리 실패를 0으로 표현하지 않음.
        // main staffing(required/confirmed/shortage)은 영향 없음.
        try {
          const pendingSnap = await db.collection("applications")
            .where("businessId", "==", bizId)
            .where("status",     "==", "PENDING")
            .where("workDate",   ">=", d0Ts)
            .where("workDate",   "<",  d7EndTs)
            .get();

          for (const pDoc of pendingSnap.docs) {
            const pd = pDoc.data();
            const wdTs = pd["workDate"] as admin.firestore.Timestamp | undefined;
            if (!wdTs) continue;
            const pendingDayNum = srfKstDateNum(wdTs.toDate());
            const idx = dateDateNums.indexOf(pendingDayNum);
            if (idx >= 0) dayAcc[idx].pending++;
          }
        } catch (e) {
          console.warn(
            `[staffingReadiness] ${bizId} pending 쿼리 실패 → pendingCount:null 처리:`, e
          );
          pendingAvailable = false;
        }

        // ── 5e. [HOME-V2-08B.2] 살아있는 DRAFT 존재 여부 ────────────────
        //
        // `isDeleted == false` equality 한 방으로 끝낼 수 없다. 소프트 삭제는
        // 2026-08-10에 도입됐고 backfill을 하지 않았다("마이그레이션 불필요",
        // getEffectiveActivePostingCount 주석 참조). 그래서 그 이전에 만든
        // 살아있는 DRAFT에는 필드가 아예 없고, equality 쿼리는 그것들을
        // 조용히 빠뜨린다. 필드 부재는 쿼리로 표현할 수 없다.
        //
        // limit(N) 한 장만 보고 false로 확정하지도 않는다. 삭제된 DRAFT가 N개
        // 쌓여 있고 N+1번째가 살아있으면, Home이 실제 초안을 못 보고
        // `현재 등록된 공고가 없어요`를 띄운다.
        //
        // 그래서 cursor로 끝까지 훑되, **살아있는 문서를 만나는 즉시 멈춘다.**
        // 정상 계정의 best case는 1 read다. worst case(삭제된 DRAFT만 잔뜩)만
        // 전량을 보는데, 그때는 실제로 전량을 봐야 false를 말할 수 있다.
        let hasDraft = false;
        try {
          const DRAFT_PAGE = 100;
          let cursor: admin.firestore.QueryDocumentSnapshot | undefined;
          for (;;) {
            let q = db.collection("tos")
              .where("businessId", "==", bizId)
              .where("status", "==", "DRAFT")
              .orderBy("createdAt", "desc")
              .limit(DRAFT_PAGE);
            if (cursor) q = q.startAfter(cursor);
            const page = await q.get();
            if (page.empty) break;
            const live = page.docs.find(
              (doc) => doc.data()["isDeleted"] !== true);
            if (live) {
              hasDraft = true;
              break;
            }
            if (page.size < DRAFT_PAGE) break; // 컬렉션 소진 → false 확정
            cursor = page.docs[page.size - 1];
          }
        } catch (e) {
          // [ERROR ≠ ZERO] 조회 실패를 '초안 없음'으로 내리지 않는다.
          //   이 사업장을 실패로 표시해 기존 partial 계약에 태운다 —
          //   Home이 장애를 '공고 없음'으로 오인하면 안 된다.
          console.error(`[staffingReadiness] ${bizId} DRAFT 존재 조회 실패:`, e);
          success = false;
        }

        return {bizId, success, pendingAvailable, days: dayAcc,
          publishedCount, hasDraft};
      })
    );

    // ── 6. 전체 집계 ──────────────────────────────────────────────────────
    // pendingCount: number | null
    //   0     = 실제 대기 없음 (actual zero)
    //   N > 0 = 실제 대기 N건
    //   null  = pending 쿼리 실패 (한 사업장이라도 실패 → 전체 날짜 null)
    //           "데이터 없음"과 "0"을 구분 (ERROR≠ZERO 원칙)
    interface SrfBizDayEntry {
      businessId:     string;
      businessName:   string;
      requiredCount:  number;
      confirmedCount: number;
      shortageCount:  number;
      pendingCount:   number | null; // null = 이 사업장 pending 쿼리 실패
    }
    interface SrfDayEntry {
      date:           string;
      requiredCount:  number;
      confirmedCount: number;
      shortageCount:  number;
      pendingCount:   number | null; // null = 일부 사업장 pending 쿼리 실패
      byBusiness:     SrfBizDayEntry[];
    }

    // pendingCount 중간 합산용 (overallPendingAvailable 확정 후 null 또는 값으로 최종 처리)
    const aggPending: number[] = new Array(N_DAYS).fill(0);

    const aggDays: SrfDayEntry[] = dateLabels.map((label) => ({
      date: label, requiredCount: 0, confirmedCount: 0,
      shortageCount: 0, pendingCount: null, byBusiness: [],
    }));

    // [AH-V2-03] 사업장 단위 부분 실패를 전체 실패로 만들지 않는다.
    //   실패한 사업장의 데이터는 합산에서 제외하고(불완전한 값을 정상 합계에
    //   섞지 않는다), 몇 개가 빠졌는지를 failedBusinessCount로 전달한다.
    //   [AH-V2-03.1] 쓸 수 있는 부분합이 있다는 신호는 available이 아니라
    //   partial이다. available은 "전부 성공"이라는 기존 의미를 유지한다.
    let okBusinessCount     = 0;
    let failedBusinessCount = 0;
    let overallPendingAvailable = true;
    // [HOME-V2-08B.2] lifecycle signal — 성공한 사업장만 합산한다.
    //   실패한 사업장을 0으로 치면 장애가 '공고 없음'으로 둔갑한다.
    //   부분합이라는 사실은 기존 partial/failedBusinessCount가 전달한다.
    let publishedPostingCount = 0;
    let hasDraftPosting = false;

    for (const r of bizResults) {
      if (r.status === "rejected") {
        console.error("[staffingReadiness] 사업장 처리 실패:", r.reason);
        failedBusinessCount++;
        overallPendingAvailable = false; // rejected 사업장 pending 불명
        continue;
      }
      const {bizId, success, pendingAvailable, days} = r.value;
      if (!success) {
        // TO 쿼리 실패 → 이 사업장 집계는 불완전하다. 합산에서 제외.
        console.error(`[staffingReadiness] ${bizId} staffing 집계 불완전 — 합산 제외`);
        failedBusinessCount++;
        overallPendingAvailable = false;
        continue;
      }
      okBusinessCount++;
      if (!pendingAvailable) overallPendingAvailable = false;
      // scope 전체 합산 — 한 사업장에만 공고가 있어도 운영 상태다.
      publishedPostingCount += r.value.publishedCount;
      if (r.value.hasDraft) hasDraftPosting = true;

      const bizName = bizNameMap[bizId] ?? bizId;
      for (let i = 0; i < N_DAYS; i++) {
        const {required, confirmed, shortage, pending} = days[i];
        aggDays[i].requiredCount  += required;
        aggDays[i].confirmedCount += confirmed;
        aggDays[i].shortageCount  += shortage;
        if (pendingAvailable) aggPending[i] += pending;

        if (required > 0 || confirmed > 0 || shortage > 0 || pending > 0) {
          aggDays[i].byBusiness.push({
            businessId:     bizId,
            businessName:   bizName,
            requiredCount:  required,
            confirmedCount: confirmed,
            shortageCount:  shortage,
            pendingCount:   pendingAvailable ? pending : null,
          });
        }
      }
    }

    // pending 최종 처리: 모든 사업장 성공 시 합산값, 실패 시 null 유지
    if (overallPendingAvailable) {
      for (let i = 0; i < N_DAYS; i++) aggDays[i].pendingCount = aggPending[i];
    }

    // [AH-V2-03.1] available은 기존 의미 그대로 "전체 조회 성공"을 뜻한다.
    //   partial을 모르는 구 클라이언트는 available=false만 보고 ERROR로 빠지므로,
    //   부분합을 전체 합계로 오인하지 않는다. (OLD CLIENT + NEW SERVER 안전)
    //   신규 클라이언트는 partial을 available보다 먼저 해석해 부분합을 쓴다.
    //
    //   ALL_SUCCESS   available=true  partial=false
    //   PARTIAL       available=false partial=true
    //   ALL_FAILED    available=false partial=false
    //   EMPTY_SCOPE   available=true  partial=false
    // [HOME-V2-08B.2] lifecycle signal의 유효성은 별도 필드를 만들지 않고
    //   기존 available/partial로 판단한다. partial이면 두 값은 부분합이므로
    //   소비자는 '공고 없음'을 확정하면 안 된다.
    return {
      available: failedBusinessCount === 0,
      partial: okBusinessCount > 0 && failedBusinessCount > 0,
      failedBusinessCount,
      days: aggDays,
      publishedPostingCount,
      hasDraftPosting,
    };
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvHandleGetDayStaffingDetail,
  srvHomeKSTMidnight,
  srvHomeDateStr,
  srvHomeDateLabel,
  srvHandleGetStaffingReadiness,
};
