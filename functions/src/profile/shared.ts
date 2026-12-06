// profile/shared.ts — index.ts 에서 기계적으로 옮긴 파일(동작 변경 0 · 2026-12-03 A3-분리).
import * as admin from "firebase-admin";
import {srvActualWorkReasonOf} from "../common/attendance";
import {srvQueryAllDocs} from "../common/errors";
import {db} from "../common/firebase";
import {srvIsNonPayableZero} from "../common/payroll";
import {srvKstDayStartMs} from "../common/kst";

/** [R7-P4.4E.11C.0C.0a.6] 미처리 금전 의무의 운영 주인이 사라지는 범위. */
type SrvMoneyContinuity = {
  /** 처리 주인이 남지 않는 사업장 수. */
  orphanBusinesses: number;
  /** 그 사업장들의 APPROVED 미이체 중간정산 건수 합. */
  orphanApproved: number;
  /**
   * [R7-P4.4E.11C.0C.0a.6.1] 그 사업장들의 미확정(`calculated`)·
   * 미이체(`confirmed`) 급여 건수 합.
   *
   *   `UNPAID_WAGES` preview blocker 와 **같은 술어**다. 그리고 그 두
   *   상태를 끝내는 writer(`callableConfirmFinalWage`·
   *   `callableMarkTransferredBatch`)의 authority 는 중간정산 processor 와
   *   완전히 같다 — `assertBizAdmin` + 서브관리자 `canManageWage`.
   *   그래서 successor 판정을 공유한다.
   */
  orphanUnpaidWages: number;
  /**
   * [R7-P4.4E.11C.0C.0a.6.2] 그 사업장들의 **실근무는 있는데 아직 계산되지
   * 않은** 근태 건수.
   *
   *   `calculated`/`confirmed` 는 이미 정산이 개시된 돈이다. 그런데 출근은
   *   했고 `wageStatus` 가 아직 `pending` 인 건은 그 앞 단계다 — 계산할
   *   사람이 필요하다. 끝낼 actor 가 사라지면 이쪽이 먼저 주인을 잃는다.
   *
   *   실근무 판정은 새로 만들지 않는다 — `srvActualWorkReasonOf` 하나다.
   *   그래서 노쇼·결근(terminal 비근무)은 세지 않는다.
   */
  orphanWorkedUncalculated: number;
};

/**
 * [R7-P4.4E.11C.0C.0a.6 §2·§7] 미처리 금전 의무에 **주인이 남는가**.
 *
 *   `APPROVED` 중간정산은 이미 승인된 지급 의무다. 그런데 그것을
 *   `PROCESSED` 로 끝내는 것은 조회가 아니라 권한 있는 actor 의 operation
 *   이다. 단독 관리자가 탈퇴하면 그 사업장은 비활성화되고, 처리할 사람이
 *   아무도 남지 않을 수 있다 — 승인된 돈이 영구히 미지급으로 남는다.
 *
 *   그래서 **역할 이름으로 판단하지 않는다**(§2). 묻는 것은 하나다 —
 *   삭제 뒤에 그 request 를 발견하고 권한 검증을 통과해 PROCESSED 로
 *   끝낼 수 있는 **일반 제품 actor** 가 남는가.
 *
 *   successor 로 인정하는 capability (processor 와 **같은 술어**):
 *     · `adminIds` / `ownerId` 구성원 — canManageWage 면제 대상
 *     · `members/{uid}.permissions.canManageWage == true` 서브관리자
 *   그리고 그 계정이 실제로 쓸 수 있어야 한다(존재·active·미제재).
 *
 *   SUPER_ADMIN 은 세지 않는다(§8). 서버 guard 는 통과하지만 제품 UI 에
 *   남의 사업장 정산으로 들어가는 경로가 없다 — emergency authority 이지
 *   normal continuity 가 아니다.
 *
 *   [§19] 쿼리가 실패하면 throw 한다. "0건"으로 바꾸지 않는다 — 돈
 *   의무의 삭제 gate 에서 UNKNOWN 을 통과로 읽으면 안 된다.
 *
 * @param {string} uid 탈퇴하려는 관리자
 * @return {Promise<SrvMoneyContinuity>} 주인이 사라지는 사업장·건수
 */
async function srvCountOrphanMoneyObligations(
  uid: string
): Promise<SrvMoneyContinuity> {
  const out: SrvMoneyContinuity = {
    orphanBusinesses: 0, orphanApproved: 0, orphanUnpaidWages: 0,
    orphanWorkedUncalculated: 0,
  };
  if (typeof uid !== "string" || uid.length === 0) return out;
  // [R7-P4.4E.11C.0C.0a.6.2 §8] 미래 예정 근무를 실근무로 오인하지 않는다.
  //   `wageStatus == "pending"` 전체를 세면 아직 오지 않은 근무까지 걸려
  //   관리자 탈퇴가 과차단된다. 그래서 **오늘까지**로 범위를 좁힌다.
  //   workDate 는 이 프로젝트에서 KST 자정 instant 다.
  const todayStartTs = admin.firestore.Timestamp.fromMillis(
    srvKstDayStartMs(Date.now()));

  const bizSnap = await db.collection("businesses")
    .where("adminIds", "array-contains", uid)
    .get();
  // [BUSINESS-ARCHIVE] 운영을 종료(비활성)한 사업장도 **센다**. 이전에는 "이 탈퇴가
  //   만드는 상태가 아니다"라며 뺐지만, 돈 의무는 사업장이 닫혀도 남는다 — 소유자가
  //   운영 종료 뒤 탈퇴하면 그 사업장의 미지급·승인된 정산을 처리할 사람이 사라진다.
  //   (약속·공고 범위 집계는 여전히 살아 있는 사업장만 본다 — 닫히며 이미 정리됐다.)
  const live = bizSnap.docs;

  for (const biz of live) {
    // [R7-P4.4E.11C.0C.0a.6.1 §12] 사업장 루프와 successor 판정을 **재사용**
    //   한다. 같은 사업장을 두 번 훑는 helper 를 따로 만들지 않는다.
    //
    //   급여 쿼리 shape 는 `callableGetWithdrawBlockers` 가 이미 쓰는 것과
    //   같다(businessId equality + wageStatus equality). 그래서 신규 인덱스가
    //   필요 없다 — attendance(businessId, wageStatus, workDate) 복합
    //   인덱스의 prefix 로 서빙된다.
    const [approved, unpaidWages, pendingPast] = await Promise.all([
      db.collection("interim_settlement_requests")
        .where("businessId", "==", biz.id)
        .where("status", "==", "APPROVED")
        .count()
        .get(),
      // [H-M1] count() 는 노쇼·결근 0원(이체 불가)까지 세서 탈퇴를 영구히 막았다 → 지급 대상만 센다(공통 술어).
      srvCountPayableUnpaidWages("businessId", biz.id),
      // [§8 Option A] 같은 복합 인덱스(businessId, wageStatus, workDate)의
      //   equality+range 로 서빙된다 — 신규 인덱스가 없다. 과거/오늘 분만
      //   읽고 실근무 판정은 메모리에서 canonical helper 로 한다.
      // [server_297 · H3 같은 꼴] 끝까지 읽는다(예전 limit 500 한 페이지 뒤 메모리 실근무 판정 — 뒤의 실근무를 놓칠 수 있었다)
      srvQueryAllDocs(db.collection("attendance")
        .where("businessId", "==", biz.id)
        .where("wageStatus", "==", "pending")
        .where("workDate", "<=", todayStartTs)
        .select("status", "checkIn", "wageStatus"), 500, 10000),
    ]);
    const pendingTransfer = approved.data().count;
    let workedUncalculated = pendingPast.truncated ? 1 : 0;
    for (const att of pendingPast.docs) {
      if (srvActualWorkReasonOf(att.data())) workedUncalculated++;
    }
    if (pendingTransfer === 0 && unpaidWages === 0 &&
        workedUncalculated === 0) continue;

    const d = biz.data();
    const candidates = new Set<string>();
    for (const a of ((d["adminIds"] as string[] | undefined) ?? [])) {
      if (a && a !== uid) candidates.add(a);
    }
    const owner = d["ownerId"] as string | undefined;
    if (owner && owner !== uid) candidates.add(owner);
    const wageMembers = await biz.ref.collection("members")
      .where("permissions.canManageWage", "==", true)
      .get();
    for (const m of wageMembers.docs) {
      const mu = (m.data()["uid"] as string | undefined) ?? m.id;
      if (mu && mu !== uid) candidates.add(mu);
    }

    let hasSuccessor = false;
    if (candidates.size > 0) {
      const snaps = await db.getAll(
        ...[...candidates].map((c) => db.collection("users").doc(c)));
      hasSuccessor = snaps.some((s) => {
        if (!s.exists) return false;
        const u = s.data() ?? {};
        const status = (u["accountStatus"] as string | undefined) ?? "active";
        return status === "active" && u["isBlacklisted"] !== true;
      });
    }
    if (!hasSuccessor) {
      out.orphanBusinesses++;
      out.orphanApproved += pendingTransfer;
      out.orphanUnpaidWages += unpaidWages;
      out.orphanWorkedUncalculated += workedUncalculated;
    }
  }
  return out;
}

/**
 * [H-M1 · 판정302 §3 · 12-05] **지급 대상인** 미확정(calculated)·미이체(confirmed) 급여 건수 — 탈퇴 판정 공통 술어.
 *
 *   노쇼·결근 0원(srvIsNonPayableZero)은 이체 writer 가 notPayable 로 거절하므로 transferred 가 될 수 없다.
 *   그 건을 '미지급'으로 세면 탈퇴가 영구히 막힌다(관리자 preview·Final 이 count() 로 셌다).
 *   근로자·관리자 · preview·Final 이 이 함수 하나를 쓴다. 끝까지 읽고, 넘치면 1 이상(막음).
 *   정상 근무 0원(출근 기록 있음)은 지급 대상으로 남는다 — 판정은 status 기준.
 *
 * @param {"userId" | "businessId"} field 범위 필드
 * @param {string} id 그 값
 * @return {Promise<number>} 지급 대상 미지급 건수
 */
async function srvCountPayableUnpaidWages(field: "userId" | "businessId", id: string): Promise<number> {
  if (typeof id !== "string" || id.length === 0) return 0;
  const pages = await Promise.all(
    (["calculated", "confirmed"] as const).map((ws) => srvQueryAllDocs(
      db.collection("attendance")
        .where(field, "==", id)
        .where("wageStatus", "==", ws)
        .select("status", "finalWage"), 500, 10000)));
  let n = pages.some((p) => p.truncated) ? 1 : 0;
  for (const snap of pages) {
    for (const d of snap.docs) {
      if (srvIsNonPayableZero(
        d.get("status") as string | undefined,
        d.get("finalWage") as number | undefined)) continue;
      n++;
    }
  }
  return n;
}

/**
 * [R7-P4.4E.11C.0C.0a.6.2 §10~§15] 근로자 본인 탈퇴로 **지급 불가가
 * 되어 버릴** 확정 임금 건수.
 *
 *   `users/{uid}` 가 사라지면 그 돈은 되살릴 수 없다. 두 경로가 함께
 *   닫히기 때문이다.
 *     · `callableMarkTransferredBatch` → `srvWageSnapshotStaleReason` 이
 *       현재 계좌 버전을 `srvDocumentVersionsOf({})` = 0 으로 읽고,
 *       확정 당시 근거 버전(≥1)과 불일치하므로 `STALE_PAYMENT_SNAPSHOT`
 *     · 회복 경로 `callableRefreshWagePaymentSnapshot` 은
 *       `srvResolvePayrollReadiness` 가 `MISSING_BANK_ACCOUNT` 를 돌려줘
 *       갱신 자체가 skip 된다
 *   그리고 `calculated` 를 그 뒤에 확정하면 4필드가 비어
 *   `wageAccountReviewRequired` 로 막힌다 — 역시 되살릴 수 없다.
 *
 *   그래서 freshness 검사를 "탈퇴한 사용자면 건너뛴다"로 약화시키지
 *   않는다(§13). 대신 **지급이 끝나기 전에는 탈퇴를 완료하지 않는다.**
 *   기존 stale 안전장치는 그대로 둔다.
 *
 *   [§19-P8] 노쇼·결근은 `finalWage 0` 으로 confirmed 가 된다. 보낼 돈이
 *   없는 건으로 탈퇴를 막지 않는다 — 판정은 `srvIsNonPayableZero` 하나다.
 *
 * @param {string} uid 탈퇴하려는 근로자
 * @return {Promise<number>} 지급 대상인 미이체·미확정 급여 건수
 */
async function srvCountWorkerUnpaidPayableWages(uid: string): Promise<number> {
  if (typeof uid !== "string" || uid.length === 0) return 0;
  // [server_297 · H3 같은 꼴] 예전 limit(500) 한 페이지 뒤 메모리 필터(0원 노쇼 제외) — 앞 500건이 모두 제외 대상이면
  //   뒤의 미지급 급여가 있어도 0 → 탈퇴 통과(받을 돈 영구 이체 불가)가 가능했다. 끝까지 읽고, 넘치면 1 이상(막음).
  // [H-M1] 지급 대상 미확정·미이체 = 관리자 판정과 같은 공통 함수.
  const [payable, pend] = await Promise.all([
    srvCountPayableUnpaidWages("userId", uid),
    srvQueryAllDocs(db.collection("attendance")
      .where("userId", "==", uid)
      .where("wageStatus", "==", "pending")
      .select("status", "wageStatus", "checkIn", "workDate"), 500, 10000),
  ]);
  let n = payable + (pend.truncated ? 1 : 0);
  // [BUSINESS-ARCHIVE] **일했지만 아직 계산 전**인 건도 센다. 이 건을 남기고 탈퇴하면
  //   관리자가 나중에 계산·확정할 때 계좌가 사라져 wageAccountReviewRequired 로 막히고
  //   되살릴 수 없다(위 설명과 같은 이유). 실근무 판정은 canonical helper,
  //   오늘 이후 예정분은 세지 않는다(미래 근무는 일한 것이 아니다).
  const todayStart = srvKstDayStartMs(Date.now());
  for (const d of pend.docs) {
    const wd = d.get("workDate") as admin.firestore.Timestamp | undefined;
    if (wd && typeof wd.toMillis === "function" && wd.toMillis() > todayStart) continue;
    if (srvActualWorkReasonOf(d.data())) n++;
  }
  return n;
}

/**
 * [R7-P4.4E.11C.1.2] 탈퇴 후에도 **활성으로 남을** 사업장의 stale owner 집계.
 *
 *   `.11C.1` runtime 에서 실측한 상태는 이것이었다.
 *
 *     business 존재 · isApproved · deactivatedAt 없음
 *     adminIds = [생존 관리자]
 *     ownerId  = 삭제된 uid
 *     users/{ownerId} 없음
 *
 *   그런데 고용주 날인 gate 는 `business.ownerId` → `users/{ownerId}.
 *   sealBase64` 를 본다(`employerSealPresent`). 그 문서가 사라지면
 *   `NO_EMPLOYER_SEAL` 이 되어 신규 공고·예약 게시·지원·확정·초대수락이
 *   전부 막힌다. 사업장은 살아 있는 것처럼 보이는데 아무것도 할 수 없다.
 *
 *   그래서 **현재 상태가 아니라 삭제 후 상태**로 판정한다(§50).
 *     · 이미 `deactivatedAt` → 신규 모집 능력이 없으므로 모순이 아니다
 *     · `adminIds == [uid]` 이고 정리가 돌 role 이면 → 정리가 비활성화한다
 *     · 그 밖에 활성으로 남는다면 → 유효한 owner/signer 없이 남는다
 *
 *   `adminIds` 가 아니라 **`ownerId`** 로 조회하는 이유: 삭제 정리와 preview
 *   는 둘 다 `adminIds array-contains` 로 사업장을 찾는다. rules [SEC-100]
 *   은 관리자가 **자기 uid 를 adminIds 에서 제거**하는 것을 허용하므로,
 *   owner 가 adminIds 에서 빠진 사업장은 그 두 경로에 아예 보이지 않는다.
 *   그 상태가 정확히 "정리도 preview 도 지나치는데 활성으로 남는" 경우다.
 *
 *   [§80] 쿼리 실패는 0 이 아니다. 모르면 막는다.
 */
type SrvStaleOwnerBusinesses = {
  /** 탈퇴 후 유효한 owner/signer 없이 활성으로 남을 사업장 수. */
  count: number;
  /** 쿼리 실패 — "0 곳"과 구별한다. */
  queryFailed: boolean;
};

/**
 * [R7-P4.4E.11C.1.2 §20·§49·§50] 위 집계.
 *
 * @param {string} uid 삭제 대상
 * @param {string} role 삭제 대상의 role — 사업장 정리가 도는 조건이다.
 *   정리 블록은 `BUSINESS_ADMIN`/`SUPER_ADMIN` 에서만 실행되므로, 그 밖의
 *   role 로는 단독 관리자 사업장도 비활성화되지 않는다.
 * @return {Promise<SrvStaleOwnerBusinesses>} 집계
 */
async function srvCountStaleOwnerBusinesses(
  uid: string, role: string
): Promise<SrvStaleOwnerBusinesses> {
  const out: SrvStaleOwnerBusinesses = {count: 0, queryFailed: false};
  if (typeof uid !== "string" || uid.length === 0) {
    out.queryFailed = true;
    return out;
  }
  const cleanupWillRun = role === "BUSINESS_ADMIN" || role === "SUPER_ADMIN"; // srv-common-ok: 자기 계정 종류로 탈퇴 정리 여부를 고른다 — 인가 아님
  try {
    const snap = await db.collection("businesses")
      .where("ownerId", "==", uid)
      .get();
    for (const doc of snap.docs) {
      const d = doc.data();
      if (d["deactivatedAt"]) continue;
      const adminIds = (d["adminIds"] as string[] | undefined) ?? [];
      const willBeDeactivated = cleanupWillRun &&
        adminIds.length === 1 && adminIds.includes(uid); // srv-common-ok: 유일 관리자 사업장 판정(탈퇴 정리 대상) — 인가 아님
      if (willBeDeactivated) continue;
      out.count++;
    }
  } catch (e) {
    out.queryFailed = true;
    console.error(
      "[staleOwnerBusinesses] query failed — " +
      `code=${(e as {code?: unknown})?.code ?? "unknown"}`);
  }
  return out;
}

// 같은 도메인·다른 도메인의 분리 파일이 쓰는 선언(index.ts 재수출 대상 아님).
export {
  srvCountOrphanMoneyObligations,
  srvCountWorkerUnpaidPayableWages,
  srvCountPayableUnpaidWages,
  SrvStaleOwnerBusinesses,
  srvCountStaleOwnerBusinesses,
};
